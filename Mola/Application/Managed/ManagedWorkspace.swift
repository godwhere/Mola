import Foundation
import Observation

@MainActor
@Observable
final class ManagedWorkspace {
    private struct LocalLogin: Encodable, Sendable { let subject: String }

    let configuration: ManagedConfiguration
    @ObservationIgnored let credentials: ManagedSession
    @ObservationIgnored let transport: ManagedTransport

    private(set) var capabilities: ManagedCapabilities?
    private(set) var binding: ManagedAccountBinding?
    private(set) var cloudStore: StudyStore?
    private(set) var commerce: CommerceStore?
    private(set) var usingCloud = false
    private(set) var working = false
    private(set) var syncing = false
    private(set) var authenticatedAt: Date?
    private var hasAssessmentHistory = false
    private(set) var deletionPending = false
    private(set) var deletionReceipt: String?
    private(set) var issue: String?
    private(set) var notice: String?
    private(set) var mediaUploadIssues: [UUID: String] = [:]
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var nextMediaUploadID: UUID?
    @ObservationIgnored private var opening = false
    @ObservationIgnored private var checkingArchive = false
    @ObservationIgnored private var nextArchiveCheck: ContinuousClock.Instant?
    @ObservationIgnored private weak var personalArchive: StudyStore?

    init(configuration: ManagedConfiguration, session: URLSession? = nil) {
        self.configuration = configuration
        transport = ManagedTransport(configuration: configuration, session: session)
        credentials = ManagedSession(transport: transport)
    }

    var selectedStore: StudyStore? { usingCloud ? cloudStore : nil }

    var accountClient: ManagedClient? { binding.map { ManagedClient(transport: transport, credentials: credentials, binding: $0) } }

    var anonymous: ManagedClient { ManagedClient(transport: transport, credentials: credentials, binding: nil) }

    var hasLocalSignIn: Bool {
        configuration.developerSignIn && capabilities?.developerSignIn == true
    }

    var showsAssessment: Bool { capabilities?.assessment == true || hasAssessmentHistory }

    func open(personal: StudyStore? = nil) async {
        if let personal { personalArchive = personal }
        guard !opening else { return }
        opening = true
        defer { opening = false }
        await resumeArchiveCleanup()
        do {
            if binding == nil, let recovered = try await credentials.recover(), binding == nil, !working {
                try bind(recovered)
                usingCloud = UserDefaults.standard.bool(forKey: selectionKey(recovered.accountID))
                deletionPending = try await credentials.hasPendingDeletion(recovered)
                updateCommerce()
            }
            capabilities = try await anonymous.request("/v1/capabilities")
            guard capabilities?.apiVersion == 1 else {
                capabilities = nil
                throw ManagedError(status: nil, code: "UNSUPPORTED_RESPONSE")
            }
            updateCommerce()
            issue = nil
            if !(await resumeConfirmedMigration()) { requestSync() }
            await refreshAssessmentHistory()
        } catch {
            if !(error is CancellationError) { issue = error.localizedDescription }
        }
    }

    func checkAccountArchive() async {
        guard !working, !checkingArchive else { return }
        checkingArchive = true
        defer { checkingArchive = false }
        await resumeArchiveCleanup()
        guard nextArchiveCheck.map({ $0 <= .now }) ?? true else { return }
        nextArchiveCheck = .now.advanced(by: .seconds(25))
        do {
            var owners = Set(try await credentials.trackedArchives())
            if let binding { owners.insert(binding.accountID) }
            for owner in owners {
                guard !Task.isCancelled, !working else { return }
                do { try await checkArchiveStatus(for: owner) } catch { report(error) }
            }
        } catch { report(error) }
        await resumeArchiveCleanup()
    }

    private func checkArchiveStatus(for owner: UUID) async throws {
        let expected = binding
        if let check = try await credentials.archiveStatus(for: owner) {
            guard !working else { return }
            let status = check.reply
            if status.status == .active {
                guard status.sessionActive == false, let expected, expected.accountID == owner,
                      binding == expected, !deletionPending else { return }
                if usingCloud { try SpeakingWorkRegistry.shared.quiesceForDataReplacement() }
                guard try await credentials.discardEndedSession(expected, archiveTicket: check.ticket), binding == expected else { return }
                clearSelection()
                issue = nil
                notice = "当前登录已失效。重新登录原账号可继续使用本机档案。"
                return
            }
            if let receipt = status.deletion {
                guard let personalArchive else { return }
                try saveDeletionReceipt(receipt, personal: personalArchive)
            }
            try await credentials.confirmArchiveRevocation(owner)
        } else if !deletionPending, let client = accountClient, let expected = client.binding, expected.accountID == owner {
            let identity: ManagedIdentityStatus = try await client.request("/v1/me")
            guard identity.accountID == owner else { throw ManagedError.changed }
            try await credentials.rememberArchiveTicket(identity.archiveStatusTicket, for: expected)
        }
    }

    func resumeCommerceDelivery() async {
        if let commerce {
            await commerce.resumeDeliveryIfDue()
            await commerce.resumeReconciliationIfDue()
        } else if binding != nil, capabilities == nil, !deletionPending, !working {
            await open()
        }
    }

    func challenge(for purpose: ManagedAuthenticationPurpose) async throws -> ManagedChallenge {
        let client = purpose == .signIn ? anonymous : accountClient
        guard let client else { throw ManagedError.authRequired }
        return try await client.request("/v1/auth/challenges", method: .post, body: ManagedChallengeRequest(purpose: purpose))
    }

    func exchange(_ exchange: ManagedAppleExchange, for purpose: ManagedAuthenticationPurpose) async {
        await perform {
            let existing = binding
            let client = purpose == .signIn ? anonymous : accountClient
            guard let client else { throw ManagedError.authRequired }
            let response: ManagedSessionResponse = try await client.request(
                "/v1/auth/apple", method: .post, body: exchange
            )
            try Task.checkCancellation()
            try await activate(response, replacing: purpose == .signIn ? nil : existing)
        }
    }

    func signInLocally(subject: String, key: String, reauthenticate: Bool = false) async {
        guard hasLocalSignIn else { return }
        await perform {
            let existing = binding
            let response: ManagedSessionResponse = try await anonymous.request(
                "/v1/auth/local", method: .post, body: LocalLogin(subject: subject),
                headers: ["X-Mola-Test-Key": key]
            )
            try Task.checkCancellation()
            try await activate(response, replacing: reauthenticate ? existing : nil)
        }
    }

    func selectCloud(_ value: Bool) {
        guard !value || cloudStore != nil else { return }
        do {
            try SpeakingWorkRegistry.shared.quiesceForDataReplacement()
            usingCloud = value
            if let binding { UserDefaults.standard.set(value, forKey: selectionKey(binding.accountID)) }
        } catch { report(error) }
    }

    func requestSync(pull: Bool = false) {
        guard !syncing, !working, !deletionPending, let cloudStore, let client = accountClient,
              capabilities?.sync == true, let archive = cloudStore.state.managedSync else { return }
        let pullWhenDisabled = pull || archive.needsInitialPull
        guard archive.enabled || pullWhenDisabled else { return }
        let binding = self.binding
        syncing = true
        syncTask = Task {
            do {
                let mayUpload = try await ManagedSyncCoordinator.sync(
                    client: client, store: cloudStore, explicitPull: pullWhenDisabled, uploadsAllowed: capabilities?.syncWrites != false
                )
                guard self.binding == binding else { return }
                issue = nil
                if mayUpload, capabilities?.media == true {
                    try await uploadPendingMedia(client: client, store: cloudStore)
                }
            } catch is CancellationError {
            } catch {
                if self.binding == binding {
                    report(error)
                    if !deletionPending, !working, (error as? ManagedError)?.representsAccountDeletion == true {
                        await resumeArchiveCleanup()
                    }
                }
            }
            if self.binding == binding {
                syncing = false
                syncTask = nil
            }
        }
    }

    func uploadMedia(_ asset: ManagedMedia.Attachment, client: ManagedClient, store: StudyStore) async throws {
        do {
            try await ManagedMedia.upload(asset, client: client, store: store)
            if binding == client.binding, !Task.isCancelled { mediaUploadIssues.removeValue(forKey: asset.id) }
        } catch {
            if binding == client.binding, !Task.isCancelled, ManagedMedia.isFileUploadIssue(error) {
                mediaUploadIssues[asset.id] = error.localizedDescription
            }
            throw error
        }
    }

    private func uploadPendingMedia(client: ManagedClient, store: StudyStore) async throws {
        guard let archive = store.state.managedSync, archive.enabled else { return }
        let assets = ManagedMedia.attachments(in: store.state, selection: archive.selection)
        let pending = assets.filter { asset in
            asset.contentType != nil && archive.baseline[asset.recordKey]?.isDeleted == false
                && archive.baseline[ManagedRecordKey(type: "mediaAsset", id: asset.id)] == nil
                && ManagedMedia.localExists(asset, in: store)
        }
        if !mediaUploadIssues.isEmpty {
            let ids = Set(pending.map(\.id))
            mediaUploadIssues = mediaUploadIssues.filter { ids.contains($0.key) }
        }
        let start = pending.firstIndex { $0.id == nextMediaUploadID } ?? 0
        var uploaded = false
        for offset in 0..<min(4, pending.count) {
            try Task.checkCancellation()
            let index = (start + offset) % pending.count
            do {
                try await uploadMedia(pending[index], client: client, store: store)
                uploaded = true
            } catch where ManagedMedia.isFileUploadIssue(error) {
                // The reason is shown next to this original. Other files can still fit or validate.
            }
            try Task.checkCancellation()
            nextMediaUploadID = pending[(index + 1) % pending.count].id
        }
        if uploaded { try await ManagedSyncCoordinator.pullOnly(client: client, store: store) }
    }

    func signOut() async {
        guard !working, !deletionPending, let binding else { return }
        do { try SpeakingWorkRegistry.shared.quiesceForDataReplacement() } catch { report(error); return }
        working = true
        defer { working = false }
        clearSelection()
        do {
            try await credentials.signOut(binding)
            notice = "已退出本机账号和当前会话。"
            issue = nil
        } catch {
            notice = "已退出本机，服务端撤销当前会话尚未确认。"
            issue = error.localizedDescription
        }
    }

    func loadDeletionReceipt(personal: StudyStore) {
        guard deletionReceipt == nil, let bytes = try? Data(contentsOf: receiptURL(personal: personal)),
              let receipt = String(data: bytes, encoding: .utf8), validReceipt(receipt) else { return }
        deletionReceipt = receipt
    }

    func deleteAccount(personal: StudyStore) async throws {
        guard !working, let binding, cloudStore != nil else { throw ManagedError.authRequired }
        try SpeakingWorkRegistry.shared.quiesceForDataReplacement()
        working = true
        defer { working = false }
        syncTask?.cancel()
        commerce?.stop()
        let receipt: ManagedDeletionAcceptance
        do {
            receipt = try await credentials.deleteAccount(binding)
            deletionPending = true
        } catch {
            deletionPending = (try? await credentials.hasPendingDeletion(binding)) == true
            if (error as? ManagedError)?.code == "REAUTH_REQUIRED" { authenticatedAt = nil }
            if !deletionPending { commerce?.start() }
            await resumeArchiveCleanup()
            throw error
        }
        try saveDeletionReceipt(receipt, personal: personal)
        try await credentials.confirmArchiveRevocation(binding.accountID)
        try await removeRevokedArchive(binding.accountID)
        issue = nil
        notice = "注销已受理，可用删除回执查看进度。"
    }

    func importProfile(_ plan: ManagedMigration.Plan, personal: StudyStore) async throws {
        guard !syncing, !working, !deletionPending, let cloud = cloudStore, let client = accountClient else {
            throw ManagedError(status: nil, code: "SYNC_BUSY")
        }
        working = true
        do {
            try await ManagedMigration.resume(plan, client: client, personal: personal, cloud: cloud,
                                              uploadsAllowed: capabilities?.syncWrites != false)
            guard binding == client.binding else { throw ManagedError.changed }
        } catch {
            working = false
            throw error
        }
        working = false
        notice = "档案迁移已确认。可在账号页切换到云账号档案。"
        issue = nil
        requestSync()
    }

    private func resumeConfirmedMigration() async -> Bool {
        guard !working, !syncing, !deletionPending, let personalArchive, let cloudStore, capabilities?.sync == true else {
            return false
        }
        do {
            guard let pending = try ManagedMigration.pendingPlan(personal: personalArchive, cloud: cloudStore,
                                                                 origin: configuration.baseURL) else { return false }
            try await importProfile(pending, personal: personalArchive)
        } catch { report(error) }
        return true
    }

    func report(_ error: Error) {
        if !(error is CancellationError) { issue = error.localizedDescription }
    }

    private func activate(_ envelope: ManagedSessionResponse, replacing old: ManagedAccountBinding?) async throws {
        // Prepare on-disk ownership before installing the incoming account credential.
        let prepared: StudyStore
        if let old, old.accountID == envelope.accountID, let cloudStore {
            prepared = cloudStore
        } else {
            prepared = try AppServices.makeManagedStudyStore(accountID: envelope.accountID, origin: configuration.baseURL)
        }
        let fresh = try await credentials.connect(envelope, preserving: old)
        if fresh != binding { clearSelection() }
        binding = fresh
        cloudStore = prepared
        authenticatedAt = envelope.authenticatedAt
        updateCommerce()
        notice = nil
    }

    private func bind(_ binding: ManagedAccountBinding) throws {
        self.cloudStore = try AppServices.makeManagedStudyStore(accountID: binding.accountID, origin: configuration.baseURL)
        self.binding = binding
    }

    private func clearSelection() {
        syncTask?.cancel()
        syncTask = nil
        syncing = false
        authenticatedAt = nil
        hasAssessmentHistory = false
        deletionPending = false
        nextArchiveCheck = nil
        mediaUploadIssues.removeAll()
        nextMediaUploadID = nil
        commerce?.stop()
        commerce = nil
        usingCloud = false
        binding = nil
        cloudStore = nil
    }

    private func selectionKey(_ accountID: UUID) -> String {
        let id = ManagedDigest.recordID([configuration.baseURL.absoluteString, accountID.uuidString])
        return "mola.managed.archive.\(id.uuidString)"
    }

    private func updateCommerce() {
        guard !deletionPending, let client = accountClient, let cloudStore,
              capabilities?.commerce == true || cloudStore.state.managedSync?.commercePendingApprovals?.isEmpty == false else {
            commerce?.stop()
            commerce = nil
            return
        }
        if commerce == nil {
            commerce = CommerceStore(client: client, archive: cloudStore)
            commerce?.start()
        }
    }

    private func refreshAssessmentHistory() async {
        guard !deletionPending, capabilities?.assessment != true, let client = accountClient else { return }
        if let status: ManagedAssessmentOptions = try? await client.request("/v1/assessment-options"), binding == client.binding {
            hasAssessmentHistory = status.hasHistory == true || status.available
        }
    }

    private func resumeArchiveCleanup() async {
        do {
            for owner in try await credentials.archivesToRemove() {
                do { try await removeRevokedArchive(owner) } catch { report(error) }
            }
        } catch { report(error) }
    }

    private func removeRevokedArchive(_ accountID: UUID) async throws {
        UserDefaults.standard.removeObject(forKey: selectionKey(accountID))
        if let binding, binding.accountID == accountID, let oldStore = cloudStore {
            let quiesceWork = usingCloud
            clearSelection()
            try oldStore.removeRevokedAccount(quiesceWork: quiesceWork)
        } else {
            try AppServices.removeManagedStudyStore(accountID: accountID, origin: configuration.baseURL)
        }
        try await credentials.finishArchiveRemoval(accountID)
        issue = nil
        notice = "已清理此设备的注销账号档案。"
    }

    private func saveDeletionReceipt(_ receipt: ManagedDeletionAcceptance, personal: StudyStore) throws {
        guard validReceipt(receipt.receipt), ["deleting", "completed"].contains(receipt.status) else {
            throw ManagedError(status: nil, code: "UNSUPPORTED_RESPONSE")
        }
        try Data(receipt.receipt.utf8).write(to: receiptURL(personal: personal), options: [.atomic, .completeFileProtection])
        deletionReceipt = receipt.receipt
    }

    private func receiptURL(personal: StudyStore) -> URL {
        let origin = ManagedDigest.recordID([configuration.baseURL.absoluteString])
        return personal.mediaDirectory.deletingLastPathComponent().appending(path: "Deletion-\(origin.uuidString).receipt")
    }

    private func validReceipt(_ receipt: String) -> Bool {
        !receipt.isEmpty && receipt.utf8.count <= 2_048 && receipt.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0)
        }
    }

    private func perform(_ operation: () async throws -> Void) async {
        guard !working else { return }
        working = true
        do {
            try await operation()
            issue = nil
            working = false
            if !(await resumeConfirmedMigration()) { requestSync() }
            await refreshAssessmentHistory()
        } catch {
            working = false
            report(error)
        }
    }
}
