import CryptoKit
import Foundation

enum ManagedValue: Codable, Equatable, Sendable {
    case object([String: ManagedValue]), array([ManagedValue]), string(String)
    case integer(Int64), decimal(Double), boolean(Bool), null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .boolean(value) }
        else if let value = try? container.decode(Int64.self) { self = .integer(value) }
        else if let value = try? container.decode(Double.self) { self = .decimal(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([ManagedValue].self) { self = .array(value) }
        else { self = .object(try container.decode([String: ManagedValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var destination = encoder.singleValueContainer()
        switch self {
        case let .object(value): try destination.encode(value)
        case let .array(value): try destination.encode(value)
        case let .string(value): try destination.encode(value)
        case let .integer(value): try destination.encode(value)
        case let .decimal(value): try destination.encode(value)
        case let .boolean(value): try destination.encode(value)
        case .null: try destination.encodeNil()
        }
    }

    subscript(key: String) -> Self? { fields?[key] }

    var fields: [String: Self]? {
        if case let .object(fields) = self { return fields }
        return nil
    }

    var elements: [Self]? {
        if case let .array(elements) = self { return elements }
        return nil
    }

    var text: String? {
        if case let .string(text) = self { return text }
        return nil
    }

    var number: Double? {
        switch self {
        case let .integer(number): Double(number)
        case let .decimal(number): number
        default: nil
        }
    }

    func replacing(at path: ArraySlice<String>, with newValue: Self?) -> Self {
        guard let segment = path.first else { return newValue ?? .null }
        var values = fields ?? [:]
        if path.count == 1 { values[segment] = newValue }
        else { values[segment] = (values[segment] ?? .object([:])).replacing(at: path.dropFirst(), with: newValue) }
        return .object(values)
    }

    func value(at path: [String]) -> Self? {
        path.reduce(Optional(self)) { current, key in current?[key] }
    }

    static func encodeValue(_ value: some Encodable) throws -> Self {
        try JSONDecoder().decode(Self.self, from: JSONEncoder().encode(value))
    }

    func stableData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

enum ManagedDigest {
    static func hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func recordID(_ parts: [String]) -> UUID {
        let name = parts.map { "\($0.utf8.count):\($0)" }.joined()
        let hash = Array(SHA256.hash(data: Data(name.utf8)).prefix(16))
        return UUID(uuid: (
            hash[0], hash[1], hash[2], hash[3], hash[4], hash[5], (hash[6] & 0x0f) | 0x80,
            hash[7], (hash[8] & 0x3f) | 0x80, hash[9], hash[10], hash[11], hash[12], hash[13], hash[14], hash[15]
        ))
    }
}

struct ManagedSyncSelection: Codable, Equatable, Sendable {
    var records = true
    var drafts = true
    var expressions = true
    var recordings = false
    var privateResources = false
}

enum ManagedMutationCommand: String, Codable, Sendable { case append, upsert, appendRevision, resolveConflict, delete }

struct ManagedRecordKey: Codable, Hashable, Sendable {
    let type: String
    let id: UUID
}

struct PersonalMigration: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable { case confirmed, frozen, attached }

    let id: UUID
    let accountID: UUID
    let origin: URL
    var phase = Phase.confirmed
}

struct ManagedSyncMutation: Codable, Sendable {
    let opID: UUID
    let entityType: String
    let entityID: UUID
    let command: ManagedMutationCommand
    var baseRevision: Int?
    var schemaVersion = 1
    var payload: ManagedValue

    var key: ManagedRecordKey { ManagedRecordKey(type: entityType, id: entityID) }
}

struct ManagedSyncArchive: Codable, Sendable {
    let accountID: UUID
    var clientInstanceID = UUID()
    var selection = ManagedSyncSelection()
    var enabled = false
    var pausedByUser: Bool? = false
    var cursor: String?
    var lastSyncedAt: Date?
    var baseline: [ManagedRecordKey: ManagedRemoteRecord] = [:]
    var queue: [ManagedQueuedMutation] = []
    var conflicts: [ManagedSyncConflict] = []
    var downloadedMediaIDs: Set<UUID>?
    var downloadedMediaFiles: [UUID: ManagedDownloadedMedia]?
    var confirmedDeletedMediaIDs: Set<UUID>?
    var importedMigrationID: UUID?
    var commercePendingApprovals: [String: CommercePendingApproval]?

    var needsInitialPull: Bool {
        guard !enabled, pausedByUser != true, cursor == nil, lastSyncedAt == nil else { return false }
        // Older archives have no pause marker. Existing sync state is evidence of prior use.
        return pausedByUser != nil || (baseline.isEmpty && queue.isEmpty && conflicts.isEmpty)
    }
}

struct ManagedDownloadedMedia: Codable, Sendable {
    let relativePath: String
    let sha256: String
}

struct ManagedQueuedMutation: Codable, Sendable {
    var mutation: ManagedSyncMutation
    var sent = false
    var recordKind: String?
}

struct ManagedSyncConflict: Codable, Identifiable, Sendable {
    let mutation: ManagedSyncMutation
    let code: String
    let remoteRevision: Int?
    let remote: ManagedValue?

    var id: UUID { mutation.opID }
}

struct ManagedRemoteRecord: Codable, Sendable {
    let seq: Int
    let entityType: String
    let entityID: UUID
    let serverRevision: Int
    let schemaVersion: Int
    let kind: String
    let payload: ManagedValue?

    var key: ManagedRecordKey { ManagedRecordKey(type: entityType, id: entityID) }
    var isDeleted: Bool { kind == "delete" }
}

struct ManagedPush: Encodable, Sendable {
    var protocolVersion = 1
    let expectedAccountID: UUID
    let clientInstanceID: UUID
    let operations: [ManagedSyncMutation]
}

struct ManagedPushResult: Decodable, Sendable {
    struct Receipt: Decodable, Sendable {
        let opID: UUID
        let status: String
        let serverRevision: Int?
        let code: String?
        let data: ManagedValue?
    }

    let accountID: UUID
    let syncEpoch: Int
    let results: [Receipt]
}

struct ManagedPullPage: Decodable, Sendable {
    let accountID: UUID
    let syncEpoch: Int
    let changes: [ManagedRemoteRecord]
    let nextCursor: String
    let hasMore: Bool
    let highWatermark: Int
}

struct ManagedSnapshot: Decodable, Sendable {
    let snapshotID: UUID
    let accountID: UUID
    let syncEpoch: Int
    let highWatermark: Int
    let cursor: String
    let assessmentReportCount: Int?
}

struct ManagedSnapshotPage: Decodable, Sendable {
    let records: [ManagedRemoteRecord]
    let nextOffset: Int?
    let hasMore: Bool
}

struct ManagedCloudRecord: Decodable, Sendable {
    let entityType: String
    let entityID: UUID
    let title: String?
    let taskKind: ManagedAssessmentDraft.Kind?
    let createdAt: Date?

    var key: ManagedRecordKey { ManagedRecordKey(type: entityType, id: entityID) }
}

struct ManagedCloudRecordsPage: Decodable, Sendable {
    let records: [ManagedCloudRecord]
    let nextCursor: String?
}

struct ManagedExportSnapshot: Encodable, Sendable {
    struct AssessmentReport: Codable, Sendable {
        let jobID: UUID
        let attemptID: UUID
        let taskKind: String
        let createdAt: String
        let report: ManagedValue
    }

    struct ReportPage: Decodable, Sendable {
        let reports: [AssessmentReport]
        let nextOffset: Int?
    }

    let accountID: UUID
    let exportedAt: Date
    let records: [ManagedRemoteRecord]
    let assessmentReports: [AssessmentReport]?
}
