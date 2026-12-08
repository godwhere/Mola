import Foundation

enum ManagedOutbox {
    static func captureChanges(previous: StudyState, next: inout StudyState) throws {
        guard var archive = next.managedSync else { return }
        let old = try ManagedStudyProjection.capture(previous, accountID: archive.accountID, selection: archive.selection)
        let current = try ManagedStudyProjection.capture(next, accountID: archive.accountID, selection: archive.selection)
        for (key, item) in current.sorted(by: { $0.key.id.uuidString < $1.key.id.uuidString })
        where old[key]?.payload != item.payload {
            // A stale offline edit is a conflict, even if a later push obtains a newer base.
            enqueue(key: key, command: item.command, payload: item.payload, in: &archive)
        }
        for (key, item) in old where current[key] == nil {
            enqueue(key: key, command: .delete, payload: item.payload, in: &archive)
        }
        next.managedSync = archive
    }

    static func captureUntrackedRecords(
        in state: StudyState, previousSelection: ManagedSyncSelection, includePreviouslySelected: Bool,
        archive: inout ManagedSyncArchive
    ) throws {
        let local = try ManagedStudyProjection.capture(state, accountID: archive.accountID, selection: archive.selection)
        let candidates = local.values.filter { record in
            includePreviouslySelected || !ManagedStudyProjection.includes(record.payload["recordKind"]?.text, in: previousSelection)
        }
        guard !candidates.isEmpty else { return }
        var empty = StudyState()
        empty.profile.id = archive.accountID
        empty.profile.isConfigured = true
        // Compare the same decoded study fields. The cloud payload also carries revision metadata and defaults.
        let tracked = try ManagedStudyProjection.stage(archive.baseline, archive: archive, retaining: empty)
        let expected = try ManagedStudyProjection.capture(tracked, accountID: archive.accountID, selection: archive.selection)
        for item in candidates.sorted(by: { $0.key.id.uuidString < $1.key.id.uuidString })
        where item.payload != expected[item.key]?.payload {
            let previouslySelected = ManagedStudyProjection.includes(item.payload["recordKind"]?.text, in: previousSelection)
            // A newly selected scope may have a newer cloud version that was never displayed on this device.
            enqueue(key: item.key, command: item.command, payload: item.payload, usingRemoteBase: previouslySelected, in: &archive)
        }
    }

    static func enqueue(
        key: ManagedRecordKey, command: ManagedMutationCommand, payload: ManagedValue,
        usingRemoteBase: Bool = true, in archive: inout ManagedSyncArchive
    ) {
        let oldQueue = archive.queue.last { $0.mutation.key == key }
        let remote = usingRemoteBase ? archive.baseline[key] : nil
        let base = oldQueue?.mutation.baseRevision ?? remote?.serverRevision ?? 0
        let parent: String?
        if let oldQueue, oldQueue.mutation.command == .appendRevision {
            parent = oldQueue.mutation.payload["parentRevisionID"]?.text
        } else {
            parent = remote?.payload?["headRevisionID"]?.text ?? remote?.payload?["revisionID"]?.text
        }
        let mutation = makeMutation(key: key, command: command, payload: payload, base: base, parent: parent)
        let recordKind = payload["recordKind"]?.text ?? archive.baseline[key]?.payload?["recordKind"]?.text
        archive.queue.removeAll { $0.mutation.key == key && !$0.sent }
        archive.queue.append(ManagedQueuedMutation(mutation: mutation, recordKind: recordKind))
    }

    static func appendImportChange(
        key: ManagedRecordKey, command: ManagedMutationCommand, payload: ManagedValue,
        base: Int?, parent: String?, in archive: inout ManagedSyncArchive
    ) {
        let remote = archive.baseline[key]
        let mutation = makeMutation(key: key, command: command, payload: payload, base: base ?? 0, parent: parent)
        let alreadyEdited = archive.queue.contains { $0.mutation.key == key } || archive.conflicts.contains { $0.mutation.key == key }
        if remote?.isDeleted == true || alreadyEdited || base == nil {
            if remote?.isDeleted == true, command == .delete { return }
            let code = remote?.isDeleted == true ? "ENTITY_DELETED" : alreadyEdited ? "IMPORT_LOCAL_CONFLICT" : "IMPORT_BASE_UNAVAILABLE"
            archive.conflicts.append(ManagedSyncConflict(mutation: mutation, code: code,
                                                         remoteRevision: remote?.serverRevision, remote: remote?.payload))
        } else {
            archive.queue.append(ManagedQueuedMutation(mutation: mutation, recordKind: payload["recordKind"]?.text))
        }
    }

    private static func makeMutation(
        key: ManagedRecordKey, command: ManagedMutationCommand, payload: ManagedValue, base: Int, parent: String?
    ) -> ManagedSyncMutation {
        var body = command == .delete ? .object([:]) : payload
        if command == .appendRevision, var values = payload.fields {
            values["revisionID"] = .string(UUID().uuidString.lowercased())
            values["text"] = values["value"]?["input"]?["essay"] ?? .string("")
            if let parent { values["parentRevisionID"] = .string(parent) }
            body = .object(values)
        }
        return ManagedSyncMutation(opID: UUID(), entityType: key.type, entityID: key.id,
                                   command: command, baseRevision: base, payload: body)
    }

    static func batch(in archive: inout ManagedSyncArchive, excluding deferred: Set<UUID> = []) -> [ManagedSyncMutation] {
        var queue: [ManagedSyncMutation] = []
        var entities: Set<ManagedRecordKey> = []
        for index in archive.queue.indices {
            let pending = archive.queue[index]
            guard queue.count < 5 else { break }
            guard entities.insert(pending.mutation.key).inserted,
                  !deferred.contains(pending.mutation.opID),
                  ManagedStudyProjection.includes(pending.recordKind, in: archive.selection) else { continue }
            archive.queue[index].sent = true
            queue.append(archive.queue[index].mutation)
        }
        return queue
    }

    static func apply(_ response: ManagedPushResult, sent: [ManagedSyncMutation], to archive: inout ManagedSyncArchive) throws {
        guard response.accountID == archive.accountID else { throw ManagedError.changed }
        var sentByID = Dictionary(uniqueKeysWithValues: sent.map { ($0.opID, $0) })
        for receipt in response.results {
            guard let mutation = sentByID.removeValue(forKey: receipt.opID) else {
                throw ManagedError(status: nil, code: "UNSUPPORTED_RESPONSE")
            }
            switch receipt.status {
            case "applied", "duplicate":
                if let revision = receipt.serverRevision {
                    let known = archive.baseline[mutation.key]
                    if (known?.serverRevision ?? 0) <= revision {
                        archive.baseline[mutation.key] = ManagedRemoteRecord(
                            seq: known?.seq ?? 0, entityType: mutation.entityType, entityID: mutation.entityID,
                            serverRevision: revision, schemaVersion: mutation.schemaVersion,
                            kind: mutation.command == .delete ? "delete" : "upsert",
                            payload: mutation.command == .delete ? nil : mutation.payload
                        )
                    }
                    // Only unsent changes derived from this device's own submitted operation may move forward.
                    for index in archive.queue.indices where archive.queue[index].mutation.key == mutation.key && !archive.queue[index].sent {
                        archive.queue[index].mutation.baseRevision = revision
                        if let revisionID = mutation.payload["revisionID"]?.text,
                           var fields = archive.queue[index].mutation.payload.fields,
                           archive.queue[index].mutation.command == .appendRevision {
                            fields["parentRevisionID"] = .string(revisionID)
                            archive.queue[index].mutation.payload = .object(fields)
                        }
                    }
                }
                archive.queue.removeAll { $0.mutation.opID == mutation.opID }
            case "dependencyMissing":
                continue
            default:
                archive.conflicts.append(ManagedSyncConflict(
                    mutation: mutation, code: receipt.code ?? receipt.status, remoteRevision: receipt.serverRevision, remote: receipt.data
                ))
                archive.queue.removeAll { $0.mutation.opID == mutation.opID }
            }
        }
        guard sentByID.isEmpty else { throw ManagedError(status: nil, code: "UNSUPPORTED_RESPONSE") }
    }

    static func setRecords(_ changes: [ManagedRemoteRecord], in archive: inout ManagedSyncArchive) throws {
        for change in changes {
            guard change.schemaVersion == 1, ["upsert", "delete"].contains(change.kind) else {
                throw ManagedError(status: nil, code: "UNSUPPORTED_RESPONSE")
            }
            if (archive.baseline[change.key]?.serverRevision ?? 0) > change.serverRevision { continue }
            archive.baseline[change.key] = change
            if change.isDeleted {
                for item in archive.queue where item.mutation.key == change.key && item.mutation.command != .delete {
                    archive.conflicts.append(ManagedSyncConflict(
                        mutation: item.mutation, code: "ENTITY_DELETED", remoteRevision: change.serverRevision, remote: nil
                    ))
                }
                archive.queue.removeAll { $0.mutation.key == change.key }
            }
        }
    }
}
