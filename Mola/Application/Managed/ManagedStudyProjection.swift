import Foundation

enum ManagedStudyProjection {
    struct Record {
        let key: ManagedRecordKey
        let command: ManagedMutationCommand
        let payload: ManagedValue
    }

    private enum Shape { case single, array, map, keyedPairs }
    private enum Scope { case records, drafts, expressions, resources }

    private struct Field {
        let path: [String]
        let shape: Shape
        let entity: String
        let command: ManagedMutationCommand
        let scope: Scope

        init(_ path: String, _ shape: Shape, _ entity: String, _ command: ManagedMutationCommand, _ scope: Scope) {
            self.path = path.split(separator: ".").map(String.init)
            self.shape = shape
            self.entity = entity
            self.command = command
            self.scope = scope
        }

        var name: String {
            if path == ["learning", "rewards"] { return "lessonReward" }
            return (path.first ?? "") + path.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
        }

        var serverOwned: Bool { entity == "lessonReward" }

        func included(_ selection: ManagedSyncSelection) -> Bool {
            switch scope {
            case .records: selection.records
            case .drafts: selection.drafts
            case .expressions: selection.expressions
            case .resources: selection.privateResources
            }
        }
    }

    private static let fields: [Field] = [
        Field("profile", .single, "studyProfile", .upsert, .records),
        Field("activity", .array, "studyActivity", .append, .records),
        Field("learning.lessonRun", .single, "lessonRun", .upsert, .records),
        Field("learning.additionalLessonRuns", .map, "lessonRun", .upsert, .records),
        Field("learning.listeningRuns", .array, "lessonRun", .upsert, .records),
        Field("learning.attempts", .array, "attempt", .append, .records),
        Field("learning.exposures", .array, "contentExposure", .append, .records),
        Field("learning.completions", .array, "completionEvent", .append, .records),
        Field("learning.rewards", .array, "lessonReward", .append, .records),
        Field("learning.reviewCards", .array, "reviewCard", .upsert, .expressions),
        Field("learning.reviewLog", .array, "reviewLog", .append, .expressions),
        Field("learning.expressions", .array, "expression", .upsert, .expressions),
        Field("vocabulary.runs", .array, "lessonRun", .upsert, .records),
        Field("vocabulary.sessions", .array, "lessonRun", .upsert, .records),
        Field("vocabulary.memories", .map, "reviewCard", .upsert, .records),
        Field("vocabulary.reviewLog", .array, "studyRevision", .append, .records),
        Field("vocabulary.settings", .single, "studyAnnotation", .upsert, .records),
        Field("grammar.runs", .array, "lessonRun", .upsert, .records),
        Field("grammar.reviews", .array, "reviewCard", .upsert, .records),
        Field("articles.progress", .array, "lessonRun", .upsert, .records),
        Field("articles.rereads", .array, "lessonRun", .upsert, .records),
        Field("articles.recordings", .array, "attempt", .append, .records),
        Field("articles.selfReviews", .keyedPairs, "studyAnnotation", .upsert, .records),
        Field("reading.activeRun", .single, "lessonRun", .upsert, .records),
        Field("reading.attempts", .array, "attempt", .append, .records),
        Field("reading.exposures", .array, "contentExposure", .append, .records),
        Field("writing.attempts", .array, "attempt", .append, .records),
        Field("writing.drafts", .array, "writingDraft", .appendRevision, .drafts),
        Field("writing.reviews", .keyedPairs, "studyAnnotation", .upsert, .drafts),
        Field("speaking.attempts", .array, "attempt", .append, .records),
        Field("speaking.exposures", .array, "contentExposure", .append, .records),
        Field("speaking.draft", .single, "studyAnnotation", .upsert, .drafts),
        Field("speaking.taskDrafts", .map, "studyAnnotation", .upsert, .drafts),
        Field("speaking.transcriptRevisions", .array, "studyRevision", .append, .drafts),
        Field("speaking.selfReviews", .keyedPairs, "studyAnnotation", .upsert, .drafts),
        Field("resources.items", .array, "resource", .append, .resources),
        Field("resources.transcripts", .array, "studyRevision", .append, .resources)
    ]

    static func capture(_ state: StudyState, accountID: UUID, selection: ManagedSyncSelection) throws -> [ManagedRecordKey: Record] {
        var result: [ManagedRecordKey: Record] = [:]
        var withoutTransportState = state
        withoutTransportState.managedSync = nil
        withoutTransportState.personalMigration = nil
        withoutTransportState.grammar.reconcileReviews()
        let reviewOrigins = Dictionary(grouping: state.learning.reviewLog, by: { $0.card.id })
        withoutTransportState.learning.reviewCards = state.learning.reviewCards.map { card in
            reviewOrigins[card.id]?.min { $0.reviewedAt < $1.reviewedAt }?.card ?? card
        }
        let encoded = try ManagedValue.encodeValue(withoutTransportState)
        for field in fields where field.included(selection) && !field.serverOwned {
            guard let raw = encoded.value(at: field.path) else { continue }
            for (slot, value) in slices(raw, shape: field.shape) {
                let originalID = value["id"]?.text ?? value["run"]?["id"]?.text
                let id: UUID
                if let originalID, let identifier = UUID(uuidString: originalID) {
                    id = identifier
                } else {
                    let digest = field.shape == .array ? ManagedDigest.hex(try value.stableData()) : ""
                    id = ManagedDigest.recordID([accountID.uuidString, field.name, slot ?? "", digest])
                }
                let key = ManagedRecordKey(type: field.entity, id: id)
                var payload: [String: ManagedValue] = ["recordKind": .string(field.name), "value": value]
                if let slot { payload["slot"] = .string(slot) }
                result[key] = Record(key: key, command: field.command, payload: .object(payload))
            }
        }
        return result
    }

    static func rebind(_ state: StudyState, to accountID: UUID) throws -> StudyState {
        var copy = state
        copy.managedSync = nil
        copy.personalMigration = nil
        var raw = try ManagedValue.encodeValue(copy)
        raw = replaceOwner(of: raw, from: state.profile.id, to: accountID)
        raw = raw.replacing(at: ["profile", "id"][...], with: .string(accountID.uuidString))
        return try JSONDecoder().decode(StudyState.self, from: raw.stableData())
    }

    static func includes(_ kind: String?, in selection: ManagedSyncSelection) -> Bool {
        guard let kind else { return true }
        return fields.first { $0.name == kind || $0.path.joined(separator: ".") == kind }?.included(selection) ?? true
    }

    static func recordKindMatches(_ actual: String?, _ expected: String) -> Bool {
        guard let actual else { return false }
        return actual == expected || fields.contains { $0.name == expected && $0.path.joined(separator: ".") == actual }
    }

    static func stage(
        _ records: [ManagedRecordKey: ManagedRemoteRecord],
        archive: ManagedSyncArchive,
        retaining local: StudyState
    ) throws -> StudyState {
        var copy = local
        copy.managedSync = nil
        var raw = try ManagedValue.encodeValue(copy)
        var materialized = try capture(local, accountID: archive.accountID, selection: archive.selection)
            .mapValues(\.payload)
        for (key, record) in records {
            if record.isDeleted { materialized[key] = nil }
            else if record.schemaVersion == 1, let payload = record.payload {
                materialized[key] = payload
            }
        }
        for conflict in archive.conflicts where records[conflict.mutation.key]?.isDeleted != true {
            if conflict.code != "DRAFT_BRANCH_RETAINED", conflict.mutation.command != .delete {
                materialized[conflict.mutation.key] = conflict.mutation.payload
            }
        }
        for item in archive.queue {
            let operation = item.mutation
            if records[operation.key]?.isDeleted == true { continue }
            materialized[operation.key] = operation.command == .delete ? nil : operation.payload
        }
        for field in fields where field.included(archive.selection) {
            let members = materialized.values.filter { recordKindMatches($0["recordKind"]?.text, field.name) }
            var value = merge(members, shape: field.shape)
            if value == nil, field.path == ["profile"] {
                value = try ManagedValue.encodeValue(StudyProfile(id: archive.accountID, isConfigured: true))
            }
            if value == nil, field.path == ["speaking", "draft"] {
                value = try ManagedValue.encodeValue(SpeakingDraft())
            }
            raw = raw.replacing(at: field.path[...], with: value)
        }
        var next = try JSONDecoder().decode(StudyState.self, from: raw.stableData())
        guard next.profile.id == archive.accountID else { throw ManagedError.changed }
        if archive.selection.records {
            next.grammar.reconcileReviews()
            let recordingIDs = Set(next.articles.recordings.map(\.id))
            next.articles.selfReviews = next.articles.selfReviews.filter { recordingIDs.contains($0.key) }
            next.articles.omittedRecordingIDs.formIntersection(recordingIDs)
        }
        if archive.selection.expressions {
            let schedules = Dictionary(grouping: next.learning.reviewLog, by: { $0.card.id })
            for index in next.learning.reviewCards.indices {
                let id = next.learning.reviewCards[index].id
                guard let reviews = schedules[id], let current = reviews.last else { continue }
                next.learning.reviewCards[index].repetitions = reviews.count
                next.learning.reviewCards[index].dueAt = current.reviewedAt.addingTimeInterval(
                    current.quality.interval(repetitions: reviews.count)
                )
            }
        }
        next.managedSync = archive
        return next
    }

    private static func slices(_ raw: ManagedValue, shape: Shape) -> [(String?, ManagedValue)] {
        switch shape {
        case .single: return raw == .null ? [] : [(nil, raw)]
        case .array: return (raw.elements ?? []).map { (nil, $0) }
        case .map: return (raw.fields ?? [:]).map { ($0.key, $0.value) }
        case .keyedPairs:
            let values = raw.elements ?? []
            return stride(from: 0, to: max(0, values.count - 1), by: 2).compactMap { index in
                guard let key = values[index].text else { return nil }
                return (key, values[index+1])
            }
        }
    }

    private static func merge(_ members: [ManagedValue], shape: Shape) -> ManagedValue? {
        let ordered = members.sorted { lhs, rhs in
            let left = lhs["value"] ?? .null
            let right = rhs["value"] ?? .null
            if time(left) != time(right) { return time(left) < time(right) }
            return (left["id"]?.text ?? lhs["slot"]?.text ?? "") < (right["id"]?.text ?? rhs["slot"]?.text ?? "")
        }
        switch shape {
        case .single: return ordered.last?["value"]
        case .array: return .array(ordered.compactMap { $0["value"] })
        case .map, .keyedPairs:
            var output: [String: ManagedValue] = [:]
            for member in ordered {
                if let slot = member["slot"]?.text, let value = member["value"] { output[slot] = value }
            }
            if shape == .map { return .object(output) }
            return .array(output.keys.sorted().flatMap { key in [.string(key), output[key] ?? .null] })
        }
    }

    private static func time(_ value: ManagedValue) -> Double {
        for key in ["submittedAt", "completedAt", "savedAt", "createdAt", "reviewedAt", "changedAt", "date", "firstSeenAt", "startedAt"] {
            if let time = value[key]?.number { return time }
        }
        return value["run"]?["startedAt"]?.number ?? 0
    }

    private static func replaceOwner(of value: ManagedValue, from old: UUID, to accountID: UUID) -> ManagedValue {
        switch value {
        case let .object(fields):
            var mapped = fields.mapValues { replaceOwner(of: $0, from: old, to: accountID) }
            for key in ["profileID", "ownerID", "localProfileID"] where fields[key]?.text.flatMap(UUID.init(uuidString:)) == old {
                mapped[key] = .string(accountID.uuidString)
            }
            return .object(mapped)
        case let .array(values): return .array(values.map { replaceOwner(of: $0, from: old, to: accountID) })
        default: return value
        }
    }
}
