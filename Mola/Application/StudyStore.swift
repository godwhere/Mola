import Foundation
import Observation

@MainActor
@Observable
final class StudyStore {
    private(set) var state: StudyState
    private(set) var revisionCount = 0
    private(set) var replacementCount = 0
    private(set) var storageIssue: String?
    let mediaDirectory: URL
    let cacheDirectory: URL
    let managedAccountID: UUID?

    @ObservationIgnored private var repository: (any StudyRepository)?
    @ObservationIgnored private let files: any StudyFileRepository
    @ObservationIgnored private let quiesce: @MainActor () throws -> Void
    @ObservationIgnored private var mediaTransactionID: UUID?
    @ObservationIgnored private(set) var mediaDownloadGeneration = 0

    init(
        repository: any StudyRepository,
        files: any StudyFileRepository,
        managedAccountID: UUID? = nil,
        quiesce: @escaping @MainActor () throws -> Void = {}
    ) throws {
        self.repository = repository
        self.files = files
        self.quiesce = quiesce
        mediaDirectory = files.mediaDirectory
        cacheDirectory = files.cacheDirectory
        self.managedAccountID = managedAccountID

        let stored = try repository.load()
        try files.recover(mediaTransactionID: stored.mediaTransactionID)
        var initial = stored.state
        if let accountID = managedAccountID {
            if let archive = initial.managedSync {
                guard archive.accountID == accountID, initial.profile.id == accountID else { throw ManagedError.changed }
            } else {
                initial.profile.id = accountID
                initial.profile.isConfigured = true
                initial.managedSync = ManagedSyncArchive(accountID: accountID)
                try repository.save(initial, mediaTransactionID: nil)
            }
        } else {
            guard initial.managedSync == nil else { throw ManagedError.changed }
        }
        state = initial
        mediaTransactionID = stored.mediaTransactionID
    }

    func update(_ change: (inout StudyState) throws -> Void) throws {
        guard !isMigrationRecovery else { throw ManagedError(status: nil, code: "IMPORT_SOURCE_READ_ONLY") }
        try recoverIfNecessary()
        var next = state
        try change(&next)
        next.localSequence = (state.localSequence ?? 0) + 1
        if let managedAccountID {
            guard next.profile.id == managedAccountID, next.managedSync?.accountID == managedAccountID else { throw ManagedError.changed }
            try ManagedOutbox.captureChanges(previous: state, next: &next)
        }
        try persist(next)
    }

    func applyManagedChanges(_ change: (inout StudyState) throws -> Void) throws {
        try recoverIfNecessary()
        guard let accountID = managedAccountID else { throw ManagedError.changed }
        var next = state
        try change(&next)
        guard next.managedSync?.accountID == accountID, next.profile.id == accountID else { throw ManagedError.changed }
        try persist(next)
    }

    func invalidateMediaDownloads() {
        mediaDownloadGeneration += 1
    }

    private func persist(_ next: StudyState) throws {
        guard let repository else { throw ManagedError.changed }
        try repository.save(next, mediaTransactionID: nil)
        state = next
        revisionCount += 1
    }

    var isMigrationRecovery: Bool {
        managedAccountID == nil && state.personalMigration.map { $0.phase != .confirmed } == true
    }

    func confirmMigration(_ intent: PersonalMigration, profileID: UUID) throws {
        guard managedAccountID == nil, state.profile.id == profileID else { throw ManagedError.changed }
        if let previous = state.personalMigration {
            guard previous.id == intent.id, previous.origin == intent.origin, previous.accountID == intent.accountID else {
                throw ManagedError(status: 409, code: "IMPORT_ALREADY_BOUND")
            }
            return
        }
        try recoverIfNecessary()
        var next = state
        next.personalMigration = intent
        try persist(next)
    }

    func freezeMigrationSource(_ id: UUID) throws {
        guard managedAccountID == nil, state.personalMigration?.id == id else { throw ManagedError.changed }
        guard state.personalMigration?.phase == .confirmed else { return }
        try ResourceUseCases.checkCanReplace(self)
        try recoverIfNecessary()
        try quiesce()
        var next = state
        next.personalMigration?.phase = .frozen
        try persist(next)
    }

    func attachMigrationSource(_ id: UUID) throws {
        guard isMigrationRecovery, state.personalMigration?.id == id else { throw ManagedError.changed }
        guard state.personalMigration?.phase == .frozen else { return }
        var next = state
        next.personalMigration?.phase = .attached
        try persist(next)
    }

    func startNewPersonalArchive(after id: UUID) throws {
        guard isMigrationRecovery, state.personalMigration?.id == id,
              state.personalMigration?.phase == .attached else { throw ManagedError.changed }
        try replaceWithEmptyPersonalArchive()
    }

    func removeRevokedAccount(quiesceWork: Bool) throws {
        guard let id = managedAccountID else { throw ManagedError.changed }
        repository = nil
        if quiesceWork { try quiesce() }
        try Self.removeManagedFiles(root: mediaDirectory.deletingLastPathComponent(), cache: cacheDirectory, accountID: id)
    }

    static func removeManagedFiles(root: URL, cache: URL, accountID: UUID) throws {
        guard root.lastPathComponent == accountID.uuidString, cache.lastPathComponent == accountID.uuidString else {
            throw ManagedError.changed
        }
        for path in [root, cache] {
            do { try FileManager.default.removeItem(at: path) }
            catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { }
        }
    }

    func restore(_ restored: StudyState, stagedMediaAt staged: URL) throws {
        guard managedAccountID == nil, restored.managedSync == nil, restored.personalMigration == nil,
              !isMigrationRecovery else { throw ManagedError.changed }
        try restored.validateForRestore()
        try recoverIfNecessary()
        try quiesce()
        try replace(with: restored, stagedMediaAt: staged)
    }

    private func replace(with restored: StudyState, stagedMediaAt staged: URL) throws {
        guard let repository else { throw ManagedError.changed }
        let transaction = UUID()
        do {
            try files.stageReplacement(with: staged, transactionID: transaction)
            try repository.save(restored, mediaTransactionID: transaction)
        } catch {
            do {
                try files.recover(mediaTransactionID: mediaTransactionID)
            } catch {
                storageIssue = StudyStorageError.recoveryRequired.localizedDescription
            }
            throw error
        }

        mediaTransactionID = transaction
        state = restored
        replacementCount += 1
        revisionCount += 1
        do {
            try files.recover(mediaTransactionID: transaction)
        } catch {
            // The new database and media have committed. Only deferred clean-up remains.
            storageIssue = "学习档案已保存，部分旧文件尚未清理。"
        }
    }

    func reset() throws {
        guard managedAccountID == nil, !isMigrationRecovery else { throw ManagedError.changed }
        try replaceWithEmptyPersonalArchive()
    }

    private func replaceWithEmptyPersonalArchive() throws {
        try recoverIfNecessary()
        try quiesce()
        try replace(with: StudyState(), stagedMediaAt: files.makeEmptyMediaStaging())
    }

    func recoverIfNecessary() throws {
        guard repository != nil else { throw ManagedError.changed }
        guard storageIssue != nil else { return }
        try files.recover(mediaTransactionID: mediaTransactionID)
        storageIssue = nil
    }
}
