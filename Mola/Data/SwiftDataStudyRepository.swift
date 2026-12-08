import Foundation
import SwiftData

enum StudySchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)
    static let models: [any PersistentModel.Type] = [ProfileSnapshot.self]

    @Model
    final class ProfileSnapshot {
        @Attribute(.unique) var slot: String
        var payloadVersion: Int
        var payload: Data
        var mediaTransactionID: UUID?

        init(payload: Data) {
            slot = "personal"
            payloadVersion = 3
            self.payload = payload
        }
    }
}

enum StudyMigrationPlan: SchemaMigrationPlan {
    static let schemas: [any VersionedSchema.Type] = [StudySchemaV1.self]
    static let stages: [MigrationStage] = []
}

@MainActor
final class SwiftDataStudyRepository: StudyRepository {
    private let context: ModelContext
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(url: URL) throws {
        let schema = Schema(versionedSchema: StudySchemaV1.self)
        let config = ModelConfiguration("Personal", schema: schema, url: url, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, migrationPlan: StudyMigrationPlan.self, configurations: [config])
        context = ModelContext(container)
        context.autosaveEnabled = false
    }

    func load() throws -> StoredStudy {
        if let snapshot = try record() {
            guard [1, 2, 3].contains(snapshot.payloadVersion) else { throw StudyStorageError.invalidSnapshot }
            return StoredStudy(
                state: try decoder.decode(StudyState.self, from: snapshot.payload),
                mediaTransactionID: snapshot.mediaTransactionID
            )
        }
        let state = StudyState()
        try save(state, mediaTransactionID: nil)
        return StoredStudy(state: state)
    }

    func save(_ state: StudyState, mediaTransactionID: UUID?) throws {
        let payload = try encoder.encode(state)
        let snapshot: StudySchemaV1.ProfileSnapshot
        if let existing = try record() {
            snapshot = existing
            snapshot.payload = payload
            snapshot.payloadVersion = 3
        } else {
            snapshot = StudySchemaV1.ProfileSnapshot(payload: payload)
            context.insert(snapshot)
        }
        if let mediaTransactionID {
            snapshot.mediaTransactionID = mediaTransactionID
        }
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    private func record() throws -> StudySchemaV1.ProfileSnapshot? {
        var descriptor = FetchDescriptor<StudySchemaV1.ProfileSnapshot>()
        descriptor.fetchLimit = 2
        let snapshots = try context.fetch(descriptor)
        guard snapshots.count < 2 else { throw StudyStorageError.invalidSnapshot }
        return snapshots.first
    }
}
