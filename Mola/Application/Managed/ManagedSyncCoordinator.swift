import Foundation

@MainActor
enum ManagedSyncCoordinator {
    static func enable(_ selection: ManagedSyncSelection, in store: StudyStore) throws {
        try store.applyManagedChanges { state in
            guard var archive = state.managedSync else { throw ManagedError.changed }
            let priorSelection = archive.selection
            let recoverUntracked = !archive.enabled && archive.pausedByUser != true
            archive.selection = selection
            if recoverUntracked || selection != priorSelection {
                try ManagedOutbox.captureUntrackedRecords(in: state, previousSelection: priorSelection,
                                                         includePreviouslySelected: recoverUntracked, archive: &archive)
            }
            archive.enabled = true
            archive.pausedByUser = false
            state.managedSync = archive
        }
    }

    static func pause(in store: StudyStore) throws {
        try store.applyManagedChanges {
            $0.managedSync?.enabled = false
            $0.managedSync?.pausedByUser = true
        }
    }

    static func sync(client: ManagedClient, store: StudyStore, explicitPull: Bool = false, uploadsAllowed: Bool) async throws -> Bool {
        guard let binding = client.binding, let archive = store.state.managedSync,
              binding.accountID == archive.accountID else { throw ManagedError.changed }
        var mayUpload = archive.enabled && uploadsAllowed
        if mayUpload {
            do {
                try await push(client: client, store: store)
            } catch let error as ManagedError where error.code == "SYNC_UPLOAD_DISABLED" {
                mayUpload = false
            }
        }
        if store.state.managedSync?.enabled == true || explicitPull {
            try await pull(client: client, store: store)
        }
        return mayUpload
    }

    static func resolve(_ conflict: ManagedSyncConflict, useLocal: Bool, in store: StudyStore) throws {
        try store.applyManagedChanges { state in
            guard var archive = state.managedSync else { throw ManagedError.changed }
            let key = conflict.mutation.key
            guard archive.conflicts.contains(where: { $0.id == conflict.id }) else { return }
            if useLocal {
                guard archive.baseline[key]?.isDeleted != true,
                      !["ENTITY_DELETED", "IMMUTABLE_CONFLICT"].contains(conflict.code),
                      conflict.mutation.command != .append else {
                    throw ManagedError(status: 409, code: "ENTITY_CONFLICT")
                }
                archive.queue.removeAll { $0.mutation.key == key && !$0.sent }
                ManagedOutbox.enqueue(key: key, command: conflict.mutation.command, payload: conflict.mutation.payload, in: &archive)
            }
            archive.conflicts.removeAll { $0.id == conflict.id }
            state = try ManagedStudyProjection.stage(archive.baseline, archive: archive, retaining: state)
        }
    }

    static func resolveDraft(_ record: ManagedRemoteRecord, branch: ManagedValue, keepBranch: Bool, in store: StudyStore) throws {
        try store.applyManagedChanges { state in
            guard var archive = state.managedSync, let head = archive.baseline[record.key], head.serverRevision == record.serverRevision,
                  let original = head.payload, let parent = original["headRevisionID"]?.text,
                  let branchID = branch["revisionID"]?.text, original["branches"]?.elements?.contains(branch) == true,
                  var value = (keepBranch ? branch : original).fields else { throw ManagedError.changed }
            value["headRevisionID"] = nil
            value["branches"] = nil
            value["parentRevisionID"] = .string(parent)
            value["revisionID"] = .string(UUID().uuidString.lowercased())
            value["resolvesRevisionIDs"] = .array([.string(branchID)])
            ManagedOutbox.enqueue(key: record.key, command: .resolveConflict, payload: .object(value), in: &archive)
            archive.conflicts.removeAll { $0.mutation.key == record.key && $0.mutation.payload["revisionID"]?.text == branchID }
            state = try ManagedStudyProjection.stage(archive.baseline, archive: archive, retaining: state)
        }
    }

    static func snapshot(client: ManagedClient, path: String = "/v1/sync/snapshots") async throws
        -> (head: ManagedSnapshot, changes: [ManagedRemoteRecord]) {
        let head: ManagedSnapshot = try await client.request(path, method: .post)
        guard head.accountID == client.binding?.accountID else { throw ManagedError.changed }
        var result: [ManagedRemoteRecord] = []
        var offset = 0
        for _ in 0..<600 {
            let page: ManagedSnapshotPage = try await client.request(
                "/v1/sync/snapshots/\(head.snapshotID.uuidString.lowercased())?offset=\(offset)&limit=100"
            )
            result.append(contentsOf: page.records)
            if !page.hasMore { return (head, result) }
            guard let next = page.nextOffset, next > offset else { break }
            offset = next
        }
        throw ManagedError(status: nil, code: "UNSUPPORTED_RESPONSE")
    }

    static func exportAccount(client: ManagedClient) async throws -> ManagedExportSnapshot {
        let export = try await snapshot(client: client, path: "/v1/me/export")
        var assessmentReports: [ManagedExportSnapshot.AssessmentReport]?
        if let count = export.head.assessmentReportCount {
            guard (0...10_000).contains(count) else { throw ManagedError(status: nil, code: "UNSUPPORTED_RESPONSE") }
            let snapshotID = export.head.snapshotID.uuidString.lowercased()
            var reports: [ManagedExportSnapshot.AssessmentReport] = []
            while reports.count < count {
                let offset = reports.count
                let page: ManagedExportSnapshot.ReportPage = try await client.request(
                    "/v1/me/export/\(snapshotID)/assessment-reports?offset=\(offset)&limit=100"
                )
                let expected = min(100, count - offset)
                guard page.reports.count == expected, page.nextOffset == (offset + expected < count ? offset + expected : nil) else {
                    throw ManagedError(status: nil, code: "UNSUPPORTED_RESPONSE")
                }
                reports.append(contentsOf: page.reports)
            }
            assessmentReports = reports
        }
        return ManagedExportSnapshot(accountID: export.head.accountID, exportedAt: .now,
                                     records: export.changes, assessmentReports: assessmentReports)
    }

    static func applyImport(
        _ snapshot: (head: ManagedSnapshot, changes: [ManagedRemoteRecord]), plan: ManagedMigration.Plan,
        cutoff: [ManagedRecordKey: ManagedMigration.ImportedRecord], latest: StudyState, store: StudyStore
    ) throws {
        guard snapshot.head.accountID == plan.expectedAccountID, latest.profile.id == plan.expectedAccountID else {
            throw ManagedError.changed
        }
        let localRecords = try ManagedStudyProjection.capture(latest, accountID: plan.expectedAccountID, selection: plan.selection)
        try store.applyManagedChanges { state in
            guard var archive = state.managedSync, archive.accountID == plan.expectedAccountID else { throw ManagedError.changed }
            archive.baseline.removeAll()
            try ManagedOutbox.setRecords(snapshot.changes, in: &archive)
            archive.cursor = snapshot.head.cursor
            archive.lastSyncedAt = .now
            archive.selection = plan.selection
            archive.enabled = true
            archive.pausedByUser = false
            for (key, record) in localRecords where cutoff[key]?.payload != record.payload {
                let prior = cutoff[key]
                ManagedOutbox.appendImportChange(key: key, command: record.command, payload: record.payload,
                                                 base: prior == nil ? 0 : prior?.serverRevision, parent: prior?.draftRevisionID,
                                                 in: &archive)
            }
            for (key, record) in cutoff where localRecords[key] == nil {
                ManagedOutbox.appendImportChange(key: key, command: .delete, payload: record.payload,
                                                 base: record.serverRevision, parent: record.draftRevisionID, in: &archive)
            }
            archive.importedMigrationID = plan.migrationID
            state = try ManagedStudyProjection.stage(archive.baseline, archive: archive, retaining: state)
            state.speaking.recordingOmittedFromBackup = ManagedMedia.omittedRecordings(state, media: store.mediaDirectory)
            state.articles.omittedRecordingIDs = ManagedMedia.omittedArticleRecordings(state, media: store.mediaDirectory)
        }
    }

    private static func push(client: ManagedClient, store: StudyStore) async throws {
        var deferred = Set<UUID>()
        for _ in 0..<200 {
            guard let archive = store.state.managedSync, archive.enabled, !archive.queue.isEmpty else { return }
            var pending = archive
            let batch = ManagedOutbox.batch(in: &pending, excluding: deferred)
            guard !batch.isEmpty else { return }
            try store.applyManagedChanges { $0.managedSync = pending }
            let response: ManagedPushResult = try await client.request(
                "/v1/sync/push", method: .post,
                body: ManagedPush(expectedAccountID: archive.accountID, clientInstanceID: archive.clientInstanceID, operations: batch)
            )
            try Task.checkCancellation()
            try store.applyManagedChanges { state in
                guard var current = state.managedSync else { throw ManagedError.changed }
                try ManagedOutbox.apply(response, sent: batch, to: &current)
                state.managedSync = current
            }
            if response.results.contains(where: { $0.status == "applied" || $0.status == "duplicate" }) {
                deferred.removeAll()
            } else {
                deferred.formUnion(response.results.filter { $0.status == "dependencyMissing" }.map(\.opID))
            }
        }
    }

    static func pullOnly(client: ManagedClient, store: StudyStore) async throws {
        try await pull(client: client, store: store)
    }

    private static func pull(client: ManagedClient, store: StudyStore) async throws {
        guard let archive = store.state.managedSync else { throw ManagedError.changed }
        guard let startingCursor = archive.cursor else {
            try await applySnapshot(client: client, store: store)
            return
        }
        var cursor = startingCursor
        var changes: [ManagedRemoteRecord] = []
        do {
            for _ in 0..<600 {
                let escaped = cursor.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
                let page: ManagedPullPage = try await client.request("/v1/sync/pull?cursor=\(escaped)&limit=100")
                guard page.accountID == archive.accountID else { throw ManagedError.changed }
                changes.append(contentsOf: page.changes)
                let next = page.nextCursor
                if !page.hasMore {
                    try install(changes, cursor: next, replacingBaseline: false, store: store)
                    return
                }
                guard next != cursor else { break }
                cursor = next
            }
        } catch let error as ManagedError where ["CURSOR_EXPIRED", "CURSOR_STALE", "SNAPSHOT_REQUIRED"].contains(error.code) {
            try await applySnapshot(client: client, store: store)
            return
        }
        throw ManagedError(status: nil, code: "UNSUPPORTED_RESPONSE")
    }

    private static func applySnapshot(client: ManagedClient, store: StudyStore) async throws {
        let snapshot = try await snapshot(client: client)
        try install(snapshot.changes, cursor: snapshot.head.cursor, replacingBaseline: true, store: store)
    }

    private static func install(_ changes: [ManagedRemoteRecord], cursor: String, replacingBaseline: Bool, store: StudyStore) throws {
        try Task.checkCancellation()
        try store.applyManagedChanges { state in
            guard var archive = state.managedSync else { throw ManagedError.changed }
            if !archive.enabled, archive.pausedByUser == nil {
                let previouslySynced = !archive.needsInitialPull
                if previouslySynced {
                    try ManagedOutbox.captureUntrackedRecords(in: state, previousSelection: archive.selection,
                                                             includePreviouslySelected: true, archive: &archive)
                }
                archive.pausedByUser = previouslySynced
            }
            if replacingBaseline { archive.baseline.removeAll() }
            try ManagedOutbox.setRecords(changes, in: &archive)
            archive.cursor = cursor
            archive.lastSyncedAt = .now
            state = try ManagedStudyProjection.stage(archive.baseline, archive: archive, retaining: state)
            state.speaking.recordingOmittedFromBackup = ManagedMedia.omittedRecordings(state, media: store.mediaDirectory)
            state.articles.omittedRecordingIDs = ManagedMedia.omittedArticleRecordings(state, media: store.mediaDirectory)
        }
    }
}
