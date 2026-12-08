import Foundation

struct ImportedGrammarPack: Decodable, Sendable {
    let schemaVersion: Int
    let version: String
    let source: String
    let sourceURL: URL
    let sourceCommit: String
    let lessons: [GrammarLesson]

    var isValid: Bool {
        schemaVersion == 1 && version == "grammar-personal-v1" && lessons.count == 60
            && source.contains("BandReady") && source.contains("CC0-1.0")
            && sourceURL.absoluteString == "https://github.com/Luxshan2000/ielts-prep"
            && sourceCommit == "b2d67d409e69be60962ca2d123733be0d572761e"
            && Set(lessons.map(\.id)).count == lessons.count
            && Set(lessons.map(\.category)) == Set(GrammarCategory.allCases)
            && lessons.allSatisfy { $0.id.hasPrefix("br-grammar-") && $0.isValid && $0.questions.count == 5 }
            && Set(lessons.flatMap(\.questions).map(\.id)).count == 300
    }
}

enum ImportedGrammarCatalog {
    private static let bundledPack = Result { try load() }

    static var lessons: [GrammarLesson] { (try? bundledPack.get().lessons) ?? [] }

    static var issue: String? {
        if case .failure = bundledPack { return ImportedGrammarIssue.invalidPack.localizedDescription }
        return nil
    }

    static func source(for id: String) -> String? {
        guard let pack = try? bundledPack.get(), pack.lessons.contains(where: { $0.id == id }) else { return nil }
        return pack.source
    }

    /// Decode once for the app; tests can explicitly load to detect a missing resource.
    static func load(in bundle: Bundle = .main) throws -> ImportedGrammarPack {
        guard let url = bundle.url(forResource: "MolaGrammarPack", withExtension: "json", subdirectory: "Resources/ContentPacks")
            ?? bundle.url(forResource: "MolaGrammarPack", withExtension: "json", subdirectory: "ContentPacks")
            ?? bundle.url(forResource: "MolaGrammarPack", withExtension: "json") else {
            throw ImportedGrammarIssue.missingPack
        }
        let pack = try JSONDecoder().decode(ImportedGrammarPack.self, from: Data(contentsOf: url))
        guard pack.isValid else { throw ImportedGrammarIssue.invalidPack }
        return pack
    }
}

enum ImportedGrammarIssue: LocalizedError {
    case missingPack, invalidPack

    var errorDescription: String? {
        "新增语法内容未能载入，请重新安装完整版本。原有课程仍可使用。"
    }
}
