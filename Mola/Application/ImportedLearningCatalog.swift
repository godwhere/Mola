import Foundation

struct ImportedVocabularyTheme: Decodable, Identifiable, Sendable {
    let id: String
    let title: String
    let entryIDs: [String]
}

struct ImportedVocabularyBook: Decodable, Identifiable, Sendable {
    let id: String
    let title: String
    let entryIDs: [String]
}

struct ImportedLearningPack: Decodable, Sendable {
    let schemaVersion: Int
    let version: String
    let vocabulary: [VocabularyEntry]
    let themes: [ImportedVocabularyTheme]
    let vocabularyBooks: [ImportedVocabularyBook]
    let reading: [ReadingTestSet]
    let listening: [ListeningTest]
    let writing: [WritingTask]
    let speaking: [SpeakingTask]
    let sourcesByID: [String: String]

    private enum CodingKeys: CodingKey {
        case schemaVersion, version, vocabulary, themes, vocabularyBooks, expectedVocabularyCount
        case reading, listening, writing, speaking, sourcesByID
    }

    private struct SpeakingRecord: Decodable {
        let cue: SpeakingCue
        let kind: SpeakingTaskKind
        let difficulty: String

        var task: SpeakingTask {
            let level: SpeakingDifficulty = switch difficulty {
            case "starter": .starter
            case "challenge": .challenge
            default: .standard
            }
            return SpeakingTask(cue: cue, kind: kind, difficulty: level)
        }
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        version = try values.decode(String.self, forKey: .version)
        vocabulary = try values.decode([VocabularyEntry].self, forKey: .vocabulary)
        themes = try values.decode([ImportedVocabularyTheme].self, forKey: .themes)
        vocabularyBooks = try values.decodeIfPresent([ImportedVocabularyBook].self, forKey: .vocabularyBooks) ?? []
        reading = try values.decode([ReadingTestSet].self, forKey: .reading)
        listening = try values.decode([ListeningTest].self, forKey: .listening)
        writing = try values.decode([WritingTask].self, forKey: .writing)
        speaking = try values.decode([SpeakingRecord].self, forKey: .speaking).map(\.task)
        sourcesByID = try values.decode([String: String].self, forKey: .sourcesByID)
        let wordIDs = Set(vocabulary.map(\.id))
        let ids = vocabulary.map(\.id) + reading.map(\.id) + listening.map(\.id)
            + writing.map(\.id) + speaking.map(\.id)
        let expectedWords = try values.decodeIfPresent(Int.self, forKey: .expectedVocabularyCount) ?? 1_000
        guard schemaVersion == 1, ["personal-content-v1", "personal-content-v2"].contains(version),
              expectedWords >= 1_000, vocabulary.count == expectedWords,
              wordIDs.count == vocabulary.count, Set(ids).count == ids.count,
              vocabulary.allSatisfy({ $0.lexical?.isValid == true }),
              !themes.isEmpty, Set(themes.map(\.id)).count == themes.count,
              themes.allSatisfy({ !$0.title.isEmpty && !$0.entryIDs.isEmpty && Set($0.entryIDs).isSubset(of: wordIDs) }),
              Set(themes.flatMap(\.entryIDs)) == wordIDs,
              Set(vocabularyBooks.map(\.id)).count == vocabularyBooks.count,
              vocabularyBooks.allSatisfy({ !$0.title.isEmpty && !$0.entryIDs.isEmpty
                  && Set($0.entryIDs).count == $0.entryIDs.count
                  && Set($0.entryIDs).isSubset(of: wordIDs) }),
              (version == "personal-content-v1" || vocabularyBooks.contains {
                  $0.id == ImportedLearningCatalog.bookID && Set($0.entryIDs) == wordIDs
              }),
              ids.allSatisfy({ sourcesByID[$0]?.isEmpty == false }) else {
            throw ImportedLearningIssue.invalidPack
        }
    }
}

enum ImportedLearningCatalog {
    static let bookID = "ielts-core-1000"
    private static let bundledPack = Result { try load() }

    static var vocabulary: [VocabularyEntry] { (try? bundledPack.get().vocabulary) ?? [] }
    static var themes: [ImportedVocabularyTheme] { (try? bundledPack.get().themes) ?? [] }
    static var books: [ImportedVocabularyBook] {
        guard let pack = try? bundledPack.get() else { return [] }
        if !pack.vocabularyBooks.isEmpty { return pack.vocabularyBooks }
        return [ImportedVocabularyBook(id: bookID, title: "雅思核心 · 1,000 词", entryIDs: pack.vocabulary.map(\.id))]
    }
    static var reading: [ReadingTestSet] { (try? bundledPack.get().reading) ?? [] }
    static var listening: [ListeningTest] { (try? bundledPack.get().listening) ?? [] }
    static var writing: [WritingTask] { (try? bundledPack.get().writing) ?? [] }
    static var speaking: [SpeakingTask] { (try? bundledPack.get().speaking) ?? [] }

    static var issue: String? {
        if case .failure = bundledPack { return ImportedLearningIssue.invalidPack.localizedDescription }
        return nil
    }

    static func source(for id: String) -> String? { try? bundledPack.get().sourcesByID[id] }

    /// Decoded once for normal use; an explicit load also lets packaging checks report the original error.
    static func load(in bundle: Bundle = .main) throws -> ImportedLearningPack {
        guard let url = bundle.url(forResource: "MolaLearningPack", withExtension: "json", subdirectory: "Resources/ContentPacks")
            ?? bundle.url(forResource: "MolaLearningPack", withExtension: "json", subdirectory: "ContentPacks")
            ?? bundle.url(forResource: "MolaLearningPack", withExtension: "json") else {
            throw ImportedLearningIssue.missingPack
        }
        return try JSONDecoder().decode(ImportedLearningPack.self, from: Data(contentsOf: url))
    }
}

enum ImportedLearningIssue: LocalizedError {
    case missingPack, invalidPack

    var errorDescription: String? {
        "新增学习内容未能载入，请重新安装完整版本。原有练习仍可使用。"
    }
}
