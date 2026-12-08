import Foundation

@MainActor
enum ManagedMigration {
    struct Plan: Codable, Sendable {
        let migrationID: UUID
        let sourceProfileID: UUID
        let expectedAccountID: UUID
        let localSequence: Int
        let selection: ManagedSyncSelection
        let itemCount: Int
        let chunkHashes: [String]
    }

    struct ImportedRecord {
        let payload: ManagedValue
        let serverRevision: Int?
        let draftRevisionID: String?
    }

    private struct Manifest: Encodable, Sendable {
        let migrationID: UUID
        let sourceProfileID: UUID
        let expectedAccountID: UUID
        let localSequence: Int
        let chunkHashes: [String]
        let includeRecordings: Bool
        let includePrivateResources: Bool
    }

    private struct Receipt: Decodable, Sendable {
        struct Commit: Decodable, Sendable {
            struct RecordBase: Decodable, Sendable {
                let opID: UUID
                let serverRevision: Int
                let draftRevisionID: UUID?
            }

            let localSequence: Int
            let highWatermark: Int
            let recordBases: [RecordBase]?
        }

        let migrationID: UUID
        let status: String
        let receivedChunks: [Int]
        let totalChunks: Int
        let receipt: Commit?
    }

    private struct SourceBinding: Codable {
        let server: URL
        let accountID: UUID
    }

    private static func directory(in cloud: StudyStore) -> URL {
        cloud.mediaDirectory.deletingLastPathComponent().appending(path: "ProfileImport", directoryHint: .isDirectory)
    }

    static func plan(in cloud: StudyStore) throws -> Plan? {
        let path = directory(in: cloud).appending(path: "Plan.json")
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        let plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: path))
        guard plan.expectedAccountID == cloud.managedAccountID else { throw ManagedError.changed }
        return plan
    }

    static func recoveryURL(in cloud: StudyStore) -> URL {
        directory(in: cloud).appending(path: "本机档案迁移前备份.molabackup")
    }

    static func pendingPlan(personal: StudyStore, cloud: StudyStore, origin: URL) throws -> Plan? {
        guard let intent = personal.state.personalMigration, intent.phase != .attached,
              intent.accountID == cloud.managedAccountID, intent.origin == origin else { return nil }
        guard let plan = try plan(in: cloud), plan.migrationID == intent.id,
              plan.sourceProfileID == personal.state.profile.id else { throw ResourceFailure.integrity }
        return plan
    }

    static func prepare(personal: StudyStore, cloud: StudyStore, origin: URL, selection: ManagedSyncSelection) async throws -> Plan {
        if let existing = try plan(in: cloud) { return existing }
        guard let account = cloud.managedAccountID, personal.managedAccountID == nil else { throw ManagedError.changed }
        try ResourceUseCases.checkCanReplace(personal)

        let original = personal.state
        let media = personal.mediaDirectory
        try checkSourceBinding(for: personal, origin: origin, account: account)

        let rebound = try ManagedStudyProjection.rebind(original, to: account)
        let records = try ManagedStudyProjection.capture(rebound, accountID: account, selection: selection)
        guard !records.isEmpty else { throw ManagedError(status: 422, code: "IMPORT_EMPTY") }
        var pending = ManagedSyncArchive(accountID: account)
        let priority = ["studyProfile": 0, "lessonRun": 1, "attempt": 2, "reviewCard": 3, "completionEvent": 5]
        let ordered = records.values.sorted { left, right in
            let first = priority[left.key.type] ?? 4
            let second = priority[right.key.type] ?? 4
            return first == second ? left.key.id.uuidString < right.key.id.uuidString : first < second
        }
        for record in ordered {
            ManagedOutbox.enqueue(key: record.key, command: record.command, payload: record.payload, in: &pending)
        }
        let chunks = try chunk(pending.queue.map(\.mutation))
        let plan = Plan(migrationID: UUID(), sourceProfileID: original.profile.id, expectedAccountID: account,
                        localSequence: original.localSequence ?? 0, selection: selection, itemCount: records.count,
                        chunkHashes: chunks.map(ManagedDigest.hex))

        let backup = try await Task.detached(priority: .utility) {
            try MolaBackupFile.write(original, includeRecordings: true, mediaDirectory: media)
        }.value
        defer { backup.discard() }
        try Task.checkCancellation()
        guard personal.state.profile.id == original.profile.id else { throw ManagedError.changed }
        let folder = directory(in: cloud)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let recovery = recoveryURL(in: cloud)
        if fm.fileExists(atPath: recovery.path) { try fm.removeItem(at: recovery) }
        try fm.moveItem(at: backup.url, to: recovery)
        for (index, data) in chunks.enumerated() {
            try data.write(to: folder.appending(path: "Chunk-\(index).json"), options: [.atomic, .completeFileProtection])
        }
        try JSONEncoder().encode(plan)
            .write(to: folder.appending(path: "Plan.json"), options: [.atomic, .completeFileProtection])
        return plan
    }

    static func resume(_ plan: Plan, client: ManagedClient, personal: StudyStore, cloud: StudyStore,
                       uploadsAllowed: Bool = true) async throws {
        guard let binding = client.binding, binding.accountID == plan.expectedAccountID,
              cloud.managedAccountID == binding.accountID, personal.state.profile.id == plan.sourceProfileID else {
            throw ManagedError.changed
        }
        if cloud.state.managedSync?.importedMigrationID == plan.migrationID {
            if personal.isMigrationRecovery { try personal.attachMigrationSource(plan.migrationID) }
            return
        }

        let origin = client.transport.configuration.baseURL
        try checkSourceBinding(for: personal, origin: origin, account: binding.accountID)
        try personal.confirmMigration(PersonalMigration(id: plan.migrationID, accountID: binding.accountID, origin: origin),
                                     profileID: plan.sourceProfileID)
        try JSONEncoder().encode(SourceBinding(server: origin, accountID: binding.accountID))
            .write(to: sourceBindingURL(for: personal), options: [.atomic, .completeFileProtection])

        let folder = directory(in: cloud)
        let chunks = try plan.chunkHashes.enumerated().map { index, hash in
            let data = try Data(contentsOf: folder.appending(path: "Chunk-\(index).json"))
            guard ManagedDigest.hex(data) == hash else { throw ResourceFailure.integrity }
            return data
        }
        let manifest = Manifest(migrationID: plan.migrationID, sourceProfileID: plan.sourceProfileID,
                                expectedAccountID: plan.expectedAccountID, localSequence: plan.localSequence,
                                chunkHashes: plan.chunkHashes, includeRecordings: plan.selection.recordings,
                                includePrivateResources: plan.selection.privateResources)
        let path = "/v1/profile-imports/\(plan.migrationID.uuidString.lowercased())"
        var receipt: Receipt
        do { receipt = try await client.request(path) }
        catch let error as ManagedError where error.code == "IMPORT_NOT_FOUND" && uploadsAllowed {
            receipt = try await client.request("/v1/profile-imports", method: .post, body: manifest)
        }
        try verify(receipt, plan: plan)
        if receipt.status != "committed" {
            guard uploadsAllowed else { throw ManagedError(status: 403, code: "SYNC_UPLOAD_DISABLED") }
            for (index, data) in chunks.enumerated() where !receipt.receivedChunks.contains(index) {
                let result = try await client.bytes("\(path)/chunks/\(index)", method: .put, payload: data,
                                                    headers: ["X-Chunk-SHA256": plan.chunkHashes[index]])
                try verify(try ManagedTransport.decoder().decode(Receipt.self, from: result), plan: plan)
            }
            receipt = try await client.request("\(path)/commit", method: .post)
        }
        try verify(receipt, plan: plan)
        guard receipt.status == "committed", let committed = receipt.receipt, committed.localSequence == plan.localSequence else {
            throw ManagedError(status: nil, code: "UNSUPPORTED_RESPONSE")
        }

        let remote = try await ManagedSyncCoordinator.snapshot(client: client)
        try await client.credentials.check(binding)
        try Task.checkCancellation()
        guard personal.state.profile.id == plan.sourceProfileID else { throw ManagedError.changed }
        let operations = try chunks.flatMap { try JSONDecoder().decode([ManagedSyncMutation].self, from: $0) }
        let frozen = try recordsAtCommit(operations, committed: committed, remote: remote)
        try personal.freezeMigrationSource(plan.migrationID)
        let current = try ManagedStudyProjection.rebind(personal.state, to: binding.accountID)

        if plan.selection.recordings || plan.selection.privateResources {
            // Only originals which pass the integrity check are copied into the isolated partition.
            for asset in ManagedMedia.attachments(in: current, selection: plan.selection) {
                try? ManagedMedia.copyLocal(asset, from: personal.mediaDirectory, to: cloud.mediaDirectory)
            }
        }

        try ManagedSyncCoordinator.applyImport(
            remote, plan: plan, cutoff: frozen, latest: current, store: cloud
        )
        try personal.attachMigrationSource(plan.migrationID)
        for index in plan.chunkHashes.indices { try? FileManager.default.removeItem(at: folder.appending(path: "Chunk-\(index).json")) }
    }

    static func createIndependentProfile(in personal: StudyStore) async throws {
        guard let intent = personal.state.personalMigration, intent.phase == .attached else { throw ManagedError.changed }
        let folder = archivedRecoveries(in: personal)
        let preserved = folder.appending(path: "\(personal.state.profile.id.uuidString).molabackup")
        let files = FileManager.default
        if !files.fileExists(atPath: preserved.path) {
            let backup = try await ResourceUseCases.createBackup(from: personal, includeRecordings: true)
            defer { backup.discard() }
            try Task.checkCancellation()
            guard personal.state.personalMigration == intent else { throw ManagedError.changed }
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try files.moveItem(at: backup.url, to: preserved)
        }
        let attributes = try preserved.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink == false,
              try ResourceFiles.existingFileSize(preserved) > 0 else { throw ResourceFailure.integrity }
        try personal.startNewPersonalArchive(after: intent.id)
    }

    static func savedRecoveryCopies(in personal: StudyStore) -> [URL] {
        let paths = try? FileManager.default.contentsOfDirectory(at: archivedRecoveries(in: personal),
                                                                 includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        return (paths ?? []).filter { url in
            guard url.pathExtension == "molabackup", UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
            return values.isRegularFile == true && values.isSymbolicLink == false
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func archivedRecoveries(in personal: StudyStore) -> URL {
        personal.mediaDirectory.deletingLastPathComponent().appending(path: "MigrationRecoveries", directoryHint: .isDirectory)
    }

    private static func sourceBindingURL(for personal: StudyStore) -> URL {
        personal.mediaDirectory.deletingLastPathComponent().appending(path: "Imported-\(personal.state.profile.id).json")
    }

    private static func checkSourceBinding(for personal: StudyStore, origin: URL, account: UUID) throws {
        if let intent = personal.state.personalMigration, intent.origin != origin || intent.accountID != account {
            throw ManagedError(status: 409, code: "IMPORT_ALREADY_BOUND")
        }
        let path = sourceBindingURL(for: personal)
        if FileManager.default.fileExists(atPath: path.path) {
            let binding = try JSONDecoder().decode(SourceBinding.self, from: Data(contentsOf: path))
            guard binding.server == origin, binding.accountID == account else { throw ManagedError(status: 409, code: "IMPORT_ALREADY_BOUND") }
        }
    }

    private static func verify(_ receipt: Receipt, plan: Plan) throws {
        guard receipt.migrationID == plan.migrationID, receipt.totalChunks == plan.chunkHashes.count else {
            throw ManagedError.changed
        }
    }

    private static func recordsAtCommit(
        _ operations: [ManagedSyncMutation], committed: Receipt.Commit,
        remote: (head: ManagedSnapshot, changes: [ManagedRemoteRecord])
    ) throws -> [ManagedRecordKey: ImportedRecord] {
        guard remote.head.highWatermark >= committed.highWatermark else { throw ManagedError.changed }
        var bases: [UUID: Receipt.Commit.RecordBase] = [:]
        for base in committed.recordBases ?? [] {
            guard base.serverRevision > 0, bases.updateValue(base, forKey: base.opID) == nil else { throw ManagedError.changed }
        }
        if committed.recordBases != nil, bases.count != operations.count { throw ManagedError.changed }
        let watermarkRecords = remote.changes.filter { $0.seq <= committed.highWatermark && !$0.isDeleted }
        let legacyRevisions = Dictionary(watermarkRecords.map { ($0.key, $0.serverRevision) }, uniquingKeysWith: max)
        var result: [ManagedRecordKey: ImportedRecord] = [:]
        for operation in operations {
            let base = bases[operation.opID]
            let draftRevision = operation.payload["revisionID"]?.text
            if committed.recordBases != nil {
                guard let base, base.draftRevisionID == draftRevision.flatMap(UUID.init(uuidString:)) else { throw ManagedError.changed }
            }
            let fields = operation.payload.fields?.filter { !["text", "revisionID", "parentRevisionID"].contains($0.key) }
            let record = ImportedRecord(payload: .object(fields ?? [:]), serverRevision: base?.serverRevision ?? legacyRevisions[operation.key],
                                        draftRevisionID: draftRevision)
            guard result.updateValue(record, forKey: operation.key) == nil else { throw ManagedError.changed }
        }
        return result
    }

    private static func chunk(_ operations: [ManagedSyncMutation]) throws -> [Data] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var pending: [Data] = []
        var bytes = 2
        var result: [Data] = []
        func appendChunk() {
            var data = Data([91])
            for (index, item) in pending.enumerated() {
                if index > 0 { data.append(44) }
                data.append(item)
            }
            data.append(93)
            result.append(data)
            pending.removeAll(keepingCapacity: true)
            bytes = 2
        }
        for operation in operations {
            let data = try encoder.encode(operation)
            guard data.count <= 65_536 else { throw ManagedError(status: 413, code: "IMPORT_RECORD_TOO_LARGE") }
            if pending.count == 40 || bytes + data.count + 1 > 480_000 { appendChunk() }
            pending.append(data)
            bytes += data.count + 1
        }
        if !pending.isEmpty { appendChunk() }
        guard result.count <= 128 else { throw ManagedError(status: 413, code: "IMPORT_TOO_LARGE") }
        return result
    }
}
