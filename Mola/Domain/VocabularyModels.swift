import Foundation

struct VocabularyEntry: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let text: String
    let meaning: String
    let example: String
    let translation: String
    let lexical: VocabularyLexicalDetail?

    init(id: String, text: String, meaning: String, example: String, translation: String,
         lexical: VocabularyLexicalDetail? = nil) {
        self.id = id
        self.text = text
        self.meaning = meaning
        self.example = example
        self.translation = translation
        self.lexical = lexical
    }
}

struct VocabularyGroup: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let version: Int
    let title: String
    let entries: [VocabularyEntry]

    var source: String { "雅思魔啦 · \(title)" }

    var isValid: Bool {
        version > 0 && !id.isEmpty && !title.isEmpty && (3...5).contains(entries.count)
            && Set(entries.map(\.id)).count == entries.count
            && Set(entries.map(\.meaning)).count == entries.count
            && entries.allSatisfy { !$0.id.isEmpty && !$0.text.isEmpty && !$0.meaning.isEmpty && !$0.example.isEmpty }
    }
}

struct VocabularyRun: Codable, Identifiable, Sendable {
    let id: UUID
    let profileID: UUID
    let group: VocabularyGroup
    let startedAt: Date
    var cursor = 0
    var selectionID: String?
    var answers: [String: String] = [:]
    var completedAt: Date?
    var lastPracticedAt: Date?

    var isRecall: Bool { cursor >= group.entries.count }
    var entryIndex: Int { cursor % max(1, group.entries.count) }
    var currentEntry: VocabularyEntry? { group.entries.indices.contains(entryIndex) ? group.entries[entryIndex] : nil }
    var correct: Int { answers.filter { $0.key == $0.value }.count }

    var choices: [VocabularyEntry] {
        let entries = group.entries
        guard !entries.isEmpty else { return [] }
        let offset = (2 * entryIndex + 1) % entries.count
        return Array(entries.suffix(from: offset)) + Array(entries.prefix(offset))
    }

    var isValid: Bool {
        guard group.isValid, (0..<(group.entries.count * 2)).contains(cursor) else { return false }
        let ids = Set(group.entries.map(\.id))
        if let selectionID, (!ids.contains(selectionID) || !isRecall || completedAt != nil) { return false }
        if let completedAt {
            return cursor == 2 * group.entries.count - 1 && completedAt >= startedAt
                && Set(answers.keys) == ids && Set(answers.values).isSubset(of: ids)
        }
        let previous = isRecall ? group.entries.prefix(entryIndex).map(\.id) : []
        let allowed = isRecall ? group.entries.prefix(entryIndex + 1).map(\.id) : []
        let checked = Set(answers.keys)
        return checked.isSubset(of: Set(allowed)) && Set(previous).isSubset(of: checked)
            && Set(answers.values).isSubset(of: ids)
    }
}

struct VocabularyState: Codable, Sendable {
    var runs: [VocabularyRun] = []
    var sessions: [VocabularyDailySession] = []
    var memories: [String: VocabularyMemory] = [:]
    var reviewLog: [VocabularyReviewEvent] = []
    var settings = VocabularySettings()

    init() {}

    private enum CodingKeys: String, CodingKey { case runs, sessions, memories, reviewLog, settings }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        runs = try values.decodeIfPresent([VocabularyRun].self, forKey: .runs) ?? []
        sessions = try values.decodeIfPresent([VocabularyDailySession].self, forKey: .sessions) ?? []
        memories = try values.decodeIfPresent([String: VocabularyMemory].self, forKey: .memories) ?? [:]
        reviewLog = try values.decodeIfPresent([VocabularyReviewEvent].self, forKey: .reviewLog) ?? []
        settings = try values.decodeIfPresent(VocabularySettings.self, forKey: .settings) ?? VocabularySettings()
        reconcileEvidence()
    }

    var activeRun: VocabularyRun? { runs.last { $0.completedAt == nil } }
    var activeSession: VocabularyDailySession? {
        sessions.filter { $0.completedAt == nil }.min {
            $0.startedAt == $1.startedAt ? $0.id.uuidString < $1.id.uuidString : $0.startedAt < $1.startedAt
        }
    }

    func memory(entryID: String) -> VocabularyMemory? { memories[entryID] }

    /// A saved session already reserves its words before the first answer creates a memory.
    var studyPlanEntryIDs: Set<String> {
        var ids = Set(memories.keys)
        for session in sessions where session.completedAt == nil {
            ids.formUnion(session.cards.map { $0.entry.id })
        }
        for run in runs {
            ids.formUnion(run.group.entries.map(\.id))
        }
        return ids
    }

    func dueMemories(at date: Date) -> [VocabularyMemory] {
        memories.values.filter { $0.hasBeenIntroduced && $0.dueAt <= date }
            .sorted { $0.dueAt == $1.dueAt ? $0.entryID < $1.entryID : $0.dueAt < $1.dueAt }
    }

    func validateForRestore(profileID: UUID) throws {
        guard runs.allSatisfy({ $0.profileID == profileID && $0.isValid }),
              Set(runs.map(\.id)).count == runs.count,
              settings.isValid,
              sessions.allSatisfy({ $0.profileID == profileID && $0.isValid }),
              Set(sessions.map(\.id)).count == sessions.count,
              Set(sessions.flatMap { $0.cards.map(\.id) }).count == sessions.reduce(0, { $0 + $1.cards.count }),
              memories.allSatisfy({ $0.key == $0.value.entryID && $0.value.profileID == profileID && $0.value.isValid }),
              reviewLog.allSatisfy({ $0.profileID == profileID && $0.isValid }),
              Set(reviewLog.map(\.id)).count == reviewLog.count else {
            throw StudyStorageError.invalidSnapshot
        }
    }
}
