import Foundation

struct SpeakingModelResponse: Decodable, Sendable {
    struct Section: Decodable, Identifiable, Sendable {
        let question: String
        let answer: String
        var id: String { question }
    }

    let version: Int
    let source: String
    let sections: [Section]
    var followUpSections: [Section]? = nil
}

enum SpeakingModelResponseCatalog {
    private static let entries: [String: SpeakingModelResponse] = {
        let bundle = Bundle.main
        let file = "MolaSpeakingModels"
        guard let url = bundle.url(forResource: file, withExtension: "json", subdirectory: "Resources/ContentPacks")
                ?? bundle.url(forResource: file, withExtension: "json", subdirectory: "ContentPacks")
                ?? bundle.url(forResource: file, withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([String: SpeakingModelResponse].self, from: data) else { return [:] }
        return entries
    }()

    static func response(for cue: SpeakingCue) -> SpeakingModelResponse? {
        guard var entry = entries[cue.id], entry.version == cue.version, !entry.sections.isEmpty else { return nil }
        let questions = entry.sections.map(\.question)
        guard questions == [cue.prompt] || questions == cue.points else { return nil }
        if entry.followUpSections?.map(\.question) != cue.followUpQuestions?.map(\.prompt) {
            entry.followUpSections = nil
        }
        return entry
    }
}
