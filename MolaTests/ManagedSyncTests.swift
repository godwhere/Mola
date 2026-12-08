import Foundation
import Testing
@testable import Mola

@MainActor
struct ManagedSyncTests {
    @Test func archiveRevocationSurvivesRestartAndPreservesOtherCredentials() async throws {
        let url = try #require(URL(string: "https://\(UUID().uuidString).invalid"))
        let configuration = try #require(ManagedConfiguration(baseURL: url, allowsLoopback: false))
        let transport = ManagedTransport(configuration: configuration)
        let credentials = ManagedSession(transport: transport)
        let owner = UUID()
        func session(_ account: UUID) -> ManagedSessionResponse {
            ManagedSessionResponse(accountID: account, authEpoch: 1, sessionID: UUID(), accessToken: "access",
                                   refreshToken: "refresh", accessExpiresAt: Date().addingTimeInterval(3_600),
                                   authenticatedAt: Date(), archiveStatusTicket: "fixture-status-token")
        }
        _ = try await credentials.connect(session(owner))
        try await credentials.confirmArchiveRevocation(owner)

        let reopened = ManagedSession(transport: transport)
        let revoked = try await reopened.archivesToRemove()
        let signedIn = try await reopened.recover()
        #expect(revoked == [owner])
        #expect(signedIn == nil)

        let other = UUID()
        let binding = try await reopened.connect(session(other))
        try await reopened.finishArchiveRemoval(owner)
        let remaining = try await reopened.trackedArchives()
        let retainedAccess = try await reopened.accessToken(for: binding)
        #expect(remaining == [other])
        #expect(retainedAccess == "access")
        try await reopened.forget(binding)
    }

    @Test func endedSessionStatusOnlyAppliesToTheSessionThatWasChecked() async throws {
        let url = try #require(URL(string: "https://\(UUID().uuidString).invalid"))
        let configuration = try #require(ManagedConfiguration(baseURL: url, allowsLoopback: false))
        let transport = ManagedTransport(configuration: configuration)
        let credentials = ManagedSession(transport: transport)
        let owner = UUID()
        func session(_ ticket: String) -> ManagedSessionResponse {
            ManagedSessionResponse(accountID: owner, authEpoch: 1, sessionID: UUID(), accessToken: "access",
                                   refreshToken: "refresh", accessExpiresAt: Date().addingTimeInterval(3_600),
                                   authenticatedAt: Date(), archiveStatusTicket: ticket)
        }
        let binding = try await credentials.connect(session("old-status-ticket"))
        _ = try await credentials.connect(session("current-status-ticket"), preserving: binding)
        let discardedOld = try await credentials.discardEndedSession(binding, archiveTicket: "old-status-ticket")
        #expect(!discardedOld)
        try await credentials.check(binding)

        let discardedCurrent = try await credentials.discardEndedSession(binding, archiveTicket: "current-status-ticket")
        #expect(discardedCurrent)
        let reopened = ManagedSession(transport: transport)
        #expect(try await reopened.recover() == nil)
        #expect(try await reopened.trackedArchives() == [owner])
        #expect(try await reopened.archivesToRemove().isEmpty)
        let fresh = try await reopened.connect(session("fresh-status-ticket"))
        try await reopened.forget(fresh)
    }

    @Test func managedEditsAndOutboxSurviveOpeningTheIsolatedStore() throws {
        let storage = try TempStore()
        defer { storage.remove() }
        let owner = UUID()
        let cloud = try storage.open(account: owner, name: "cloud")
        let personal = try storage.open(account: nil, name: "personal")
        try personal.update { $0.profile.dailyMinutes = 40 }
        try ManagedSyncCoordinator.enable(ManagedSyncSelection(), in: cloud)
        try cloud.update { $0.profile.dailyMinutes = 25 }
        let key = ManagedRecordKey(type: "studyProfile", id: owner)
        let pending = try #require(cloud.state.managedSync?.queue.first { $0.mutation.key == key })
        let reopened = try storage.open(account: owner, name: "cloud")
        #expect(reopened.state.profile.dailyMinutes == 25)
        #expect(reopened.state.managedSync?.queue.contains { $0.mutation.opID == pending.mutation.opID } == true)
        #expect(personal.state.profile.dailyMinutes == 40)
        #expect(throws: ManagedError.self) { try storage.open(account: UUID(), name: "cloud") }
    }

    @Test func pausedDraftKeepsItsOriginalBaseAndOperationAfterReopen() throws {
        let storage = TempStore()
        defer { storage.remove() }
        let owner = UUID()
        let cloud = try storage.open(account: owner, name: "cloud")
        #expect(cloud.state.managedSync?.needsInitialPull == true)
        let now = Date()
        let drafts = try seedSyncedDrafts(in: cloud, at: now)
        let edited = try #require(drafts.first)
        try ManagedSyncCoordinator.pause(in: cloud)
        try WritingUseCases.save(WritingInput(essay: "Edited while sync is paused"), id: edited.id,
                                 editedAt: now.addingTimeInterval(1), in: cloud)
        let pending = try #require(cloud.state.managedSync?.queue.first?.mutation)
        #expect(pending.key == edited)
        #expect(pending.baseRevision == 7)
        #expect(pending.payload["parentRevisionID"]?.text == cloud.state.managedSync?.baseline[edited]?.payload?["headRevisionID"]?.text)

        let reopened = try storage.open(account: owner, name: "cloud")
        #expect(reopened.state.managedSync?.enabled == false)
        #expect(reopened.state.managedSync?.needsInitialPull == false)
        #expect(reopened.state.writing.drafts.first?.input.essay == "Edited while sync is paused")
        try ManagedSyncCoordinator.enable(ManagedSyncSelection(), in: reopened)
        #expect(reopened.state.managedSync?.queue.map(\.mutation.opID) == [pending.opID])
    }

    @Test(arguments: [false, true])
    func optingBackInFindsUntrackedEditsAndReusesSentOperations(scopeWasExcluded: Bool) throws {
        let storage = TempStore()
        defer { storage.remove() }
        let cloud = try storage.open(account: UUID(), name: "cloud")
        let now = Date()
        let drafts = try seedSyncedDrafts(in: cloud, at: now)
        let edited = drafts[0]
        try WritingUseCases.save(WritingInput(essay: "Previously sent"), id: drafts[1].id,
                                 editedAt: now.addingTimeInterval(1), in: cloud)
        var archive = try #require(cloud.state.managedSync)
        let sent = try #require(ManagedOutbox.batch(in: &archive).first)
        archive.selection.drafts = !scopeWasExcluded
        archive.enabled = scopeWasExcluded
        archive.pausedByUser = scopeWasExcluded ? false : nil
        try cloud.applyManagedChanges { state in
            state.managedSync = archive
            state.writing.drafts[0].input.essay = "Untracked local edit"
        }
        #expect(archive.needsInitialPull == false)

        try ManagedSyncCoordinator.enable(ManagedSyncSelection(), in: cloud)
        let queue = try #require(cloud.state.managedSync?.queue)
        #expect(queue.count == 2)
        #expect(queue.first?.mutation.opID == sent.opID)
        #expect(queue.first?.mutation.payload == sent.payload)
        #expect(queue.first?.sent == true)
        let recovered = try #require(queue.first { $0.mutation.key == edited }?.mutation)
        #expect(recovered.baseRevision == (scopeWasExcluded ? 0 : 7))
        let expectedParent = scopeWasExcluded ? nil : archive.baseline[edited]?.payload?["headRevisionID"]?.text
        #expect(recovered.payload["parentRevisionID"]?.text == expectedParent)
        #expect(recovered.payload["text"] == .string("Untracked local edit"))
    }

    @Test func tombstonePreservesOfflineDraftCopyWithoutResurrectingIt() throws {
        let account = UUID()
        let slot = "practice|part2|cue"
        let key = ManagedRecordKey(type: "studyAnnotation",
                                   id: ManagedDigest.recordID([account.uuidString, "speakingTaskDrafts", slot, ""]))
        let payload = ManagedValue.object(["recordKind": .string("speakingTaskDrafts"), "slot": .string(slot),
                                          "value": try ManagedValue.encodeValue(SpeakingDraft())])
        var state = StudyState()
        state.profile.id = account
        var archive = ManagedSyncArchive(accountID: account)
        ManagedOutbox.enqueue(key: key, command: .upsert, payload: payload, in: &archive)
        let removed = ManagedRemoteRecord(seq: 7, entityType: key.type, entityID: key.id, serverRevision: 2,
                                          schemaVersion: 1, kind: "delete", payload: nil)
        try ManagedOutbox.setRecords([removed], in: &archive)
        let merged = try ManagedStudyProjection.stage(archive.baseline, archive: archive, retaining: state)
        #expect(merged.speaking.taskDrafts?[slot] == nil)
        #expect(archive.queue.isEmpty)
        #expect(archive.conflicts.first?.mutation.payload == payload)
        #expect(archive.conflicts.first?.code == "ENTITY_DELETED")
    }

    @Test func disabledScopeParksItsPendingChangesAndDeletionSendsNoPayload() throws {
        let key = ManagedRecordKey(type: "writingDraft", id: UUID())
        let payload = ManagedValue.object(["recordKind": .string("writingDrafts"), "value": .object([:])])
        var archive = ManagedSyncArchive(accountID: UUID())
        ManagedOutbox.enqueue(key: key, command: .delete, payload: payload, in: &archive)
        archive.selection.drafts = false
        #expect(ManagedOutbox.batch(in: &archive).isEmpty)
        archive.selection.drafts = true
        let pending = try #require(ManagedOutbox.batch(in: &archive).first)
        #expect(pending.payload == .object([:]))
        #expect(archive.queue.first?.sent == true)
    }

    @Test func deferredDependencyAllowsIndependentRecordWithoutOvertakingSameRecord() throws {
        let draft = ManagedRecordKey(type: "writingDraft", id: UUID())
        let expression = ManagedRecordKey(type: "expression", id: UUID())
        let draftPayload = ManagedValue.object(["recordKind": .string("writingDrafts"), "value": .object([:])])
        let expressionPayload = ManagedValue.object(["recordKind": .string("learningExpressions"), "value": .object([:])])
        var archive = ManagedSyncArchive(accountID: UUID())
        ManagedOutbox.enqueue(key: draft, command: .appendRevision, payload: draftPayload, in: &archive)
        let first = try #require(ManagedOutbox.batch(in: &archive).first)
        ManagedOutbox.enqueue(key: draft, command: .appendRevision, payload: draftPayload, in: &archive)
        ManagedOutbox.enqueue(key: expression, command: .upsert, payload: expressionPayload, in: &archive)

        let ready = ManagedOutbox.batch(in: &archive, excluding: [first.opID])
        #expect(ready.map(\.key) == [expression])
        #expect(archive.queue.filter { $0.mutation.key == draft }.map(\.sent) == [true, false])
        #expect(ManagedOutbox.batch(in: &archive).first?.opID == first.opID)
    }

    @Test func archivedPersonalRecoveryKeepsPostCutoffWorkWithoutAccountMetadata() async throws {
        let storage = try TempStore()
        defer { storage.remove() }
        let personal = try storage.open(account: nil, name: "personal")
        let originalID = personal.state.profile.id
        let intent = PersonalMigration(id: UUID(), accountID: UUID(), origin: try #require(URL(string: "https://mola.invalid")))
        try personal.confirmMigration(intent, profileID: originalID)
        try personal.update { $0.profile.dailyMinutes = 35 }
        try personal.freezeMigrationSource(intent.id)
        #expect(throws: ManagedError.self) { try personal.update { $0.profile.dailyMinutes = 20 } }
        #expect(throws: ManagedError.self) { try personal.reset() }
        try personal.attachMigrationSource(intent.id)

        try await ManagedMigration.createIndependentProfile(in: personal)
        #expect(personal.state.profile.id != originalID)
        #expect(personal.state.personalMigration == nil)
        try personal.update { $0.profile.dailyMinutes = 15 }
        let recovery = try #require(ManagedMigration.savedRecoveryCopies(in: personal).first)
        let file = try MolaBackupFile.prepareRestore(from: recovery, beside: personal.mediaDirectory)
        #expect(file.state.profile.id == originalID)
        #expect(file.state.profile.dailyMinutes == 35)
        #expect(file.state.personalMigration == nil)
        #expect(file.state.managedSync == nil)
    }

    @Test func clearsTrackedDownloadsAfterReopenAndKeepsReplacementOriginals() throws {
        let storage = try TempStore()
        defer { storage.remove() }
        let owner = UUID()
        let cloud = try storage.open(account: owner, name: "cloud")
        let downloaded = Data("verified cloud bytes".utf8)
        let replacement = Data("new local original".utf8)
        let recording = "Recordings/\(UUID().uuidString).m4a"
        let resource = "Imports/\(UUID().uuidString)/original.txt"
        let mediaRoot = cloud.mediaDirectory
        for (path, bytes) in [(recording, downloaded), (resource, replacement)] {
            let target = mediaRoot.appending(path: path)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: target)
        }
        let hash = ManagedDigest.hex(downloaded)
        try cloud.applyManagedChanges { state in
            state.managedSync?.downloadedMediaFiles = [
                UUID(): ManagedDownloadedMedia(relativePath: recording, sha256: hash),
                UUID(): ManagedDownloadedMedia(relativePath: resource, sha256: hash),
            ]
        }
        let reopened = try storage.open(account: owner, name: "cloud")
        try ManagedMedia.clearDownloads(in: reopened)
        #expect(!FileManager.default.fileExists(atPath: mediaRoot.appending(path: recording).path))
        #expect(try Data(contentsOf: mediaRoot.appending(path: resource)) == replacement)
        #expect(reopened.state.managedSync?.downloadedMediaFiles == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MOLA_TEST_MEDIA_CAPACITY_URL"] != nil,
                   "Requires an isolated media capacity fixture."))
    func fullMediaQueueSkipsOversizedOriginalsAndRecoversAfterSpaceIsFreed() async throws {
        let environment = ProcessInfo.processInfo.environment
        let origin = try #require(URL(string: environment["MOLA_TEST_MEDIA_CAPACITY_URL"] ?? ""))
        try #require(origin.scheme == "http" && origin.host == "127.0.0.1")
        let configuration = try #require(ManagedConfiguration(baseURL: origin, allowsLoopback: true))
        let key = try #require(environment["MOLA_TEST_MEDIA_CAPACITY_KEY"])
        let workspace = ManagedWorkspace(configuration: configuration)
        await workspace.open()
        await workspace.signInLocally(subject: "media-capacity-qa-\(UUID().uuidString)", key: key)
        let store = try #require(workspace.cloudStore)
        let client = try #require(workspace.accountClient)

        func waitForSync() async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(12))
            while workspace.syncing, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            try #require(!workspace.syncing)
            try #require(workspace.issue == nil)
        }

        func sync() async throws {
            workspace.requestSync()
            try #require(workspace.syncing)
            try await waitForSync()
        }

        let storage = TempStore()
        try FileManager.default.createDirectory(at: storage.root, withIntermediateDirectories: true)
        defer { storage.remove() }
        func addOriginal(number: Int, size: Int) async throws -> ManagedMedia.Attachment {
            let id = try #require(UUID(uuidString: String(format: "004A19BC-9397-4F8F-A449-%012d", number)))
            let source = storage.root.appending(path: "Sample \(number).txt")
            try Data(repeating: UInt8(64 + number), count: size).write(to: source)
            let prepared = try ResourceFiles.prepare(
                selected: source, additionalTranscript: nil, mediaDirectory: store.mediaDirectory, id: id
            )
            let resource = try await ResourceUseCases.confirmImport(
                prepared, title: "Sample \(number)", source: ResourceSource(), transcriptSource: nil,
                profile: ResourceUseCases.ProfileSnapshot(store), in: store
            )
            let matching = ManagedMedia.attachments(in: store.state, selection: ManagedSyncSelection(privateResources: true))
                .first { $0.recordKey.id == resource.id }
            return try #require(matching)
        }

        try await waitForSync()
        try ManagedSyncCoordinator.enable(ManagedSyncSelection(records: false, drafts: false, expressions: false,
                                                               privateResources: true), in: store)
        let reserve = try await addOriginal(number: 1, size: 768)
        try await sync()
        try #require(ManagedMedia.cloudReady(reserve, in: store))

        var larger: [ManagedMedia.Attachment] = []
        for number in 2...5 { larger.append(try await addOriginal(number: number, size: 512)) }
        let small = try await addOriginal(number: 6, size: 128)
        try await sync()
        let quotaMessage = ManagedError(status: 413, code: "MEDIA_QUOTA_EXCEEDED").localizedDescription
        #expect(larger.allSatisfy { workspace.mediaUploadIssues[$0.id] == quotaMessage })
        #expect(!ManagedMedia.cloudReady(small, in: store))
        try await sync()
        #expect(ManagedMedia.cloudReady(small, in: store))
        #expect(workspace.mediaUploadIssues[small.id] == nil)
        for file in larger {
            #expect(!ManagedMedia.cloudReady(file, in: store))
            let path = store.mediaDirectory.appending(path: file.relativePath)
            #expect(ManagedDigest.hex(try Data(contentsOf: path)) == file.sha256)
        }

        try await ManagedMedia.deleteFromCloud(reserve, client: client, store: store)
        #expect(ManagedMedia.cloudDeleted(reserve, in: store))
        #expect(!ManagedMedia.cloudReady(reserve, in: store))
        try await sync()
        let completed = larger.filter { ManagedMedia.cloudReady($0, in: store) }
        #expect(completed.count == 1)
        #expect(completed.allSatisfy { workspace.mediaUploadIssues[$0.id] == nil })
        #expect(ManagedMedia.localExists(reserve, in: store))
        #expect(ManagedMedia.cloudReady(small, in: store))
        await workspace.signOut()
    }

    private func seedSyncedDrafts(in store: StudyStore, at now: Date) throws -> [ManagedRecordKey] {
        let tasks = Array(WritingCatalog.tasks.prefix(2))
        try #require(tasks.count == 2)
        try ManagedSyncCoordinator.enable(ManagedSyncSelection(), in: store)
        let keys = try tasks.map { task in
            let id = try WritingUseCases.open(task, in: store, at: now)
            try WritingUseCases.save(WritingInput(essay: task.title), id: id, editedAt: now, in: store)
            return ManagedRecordKey(type: "writingDraft", id: id)
        }
        try store.applyManagedChanges { state in
            var archive = try #require(state.managedSync)
            for key in keys {
                let item = try #require(archive.queue.first { $0.mutation.key == key })
                var fields = try #require(item.mutation.payload.fields)
                fields["recordKind"] = .string("writing.drafts")
                fields["headRevisionID"] = fields["revisionID"]
                fields["branches"] = .array([])
                archive.baseline[key] = ManagedRemoteRecord(seq: 7, entityType: key.type, entityID: key.id,
                                                            serverRevision: 7, schemaVersion: 1, kind: "upsert", payload: .object(fields))
            }
            archive.queue.removeAll()
            archive.cursor = "synced"
            archive.lastSyncedAt = now
            state.managedSync = archive
        }
        return keys
    }

    private struct TempStore {
        let root = FileManager.default.temporaryDirectory.appending(path: "MolaManagedTest-\(UUID())")

        @MainActor
        func open(account: UUID?, name: String) throws -> StudyStore {
            let directory = root.appending(path: name)
            let files = try StudyMediaFiles(root: directory, cacheDirectory: directory.appending(path: "Cache"))
            let repository = try SwiftDataStudyRepository(url: directory.appending(path: "State.store"))
            return try StudyStore(repository: repository, files: files, managedAccountID: account)
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }
}
