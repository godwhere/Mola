import Foundation

struct VocabularyDefinitionSense: Decodable, Identifiable, Sendable {
    enum Origin: String, Decodable, Sendable {
        case ecdict = "e", wordNet = "w", wordNetChinese = "z", chineseWordNet = "c"
        case bandReady = "b", bandReadyLesson = "t", lesson = "l"
    }

    let text: String
    let origin: Origin
    let englishGloss: String?
    var id: String { origin.rawValue + ":" + text }
    var isEnglish: Bool { origin == .wordNet || origin == .bandReady }

    var source: String {
        switch origin {
        case .ecdict: "ECDICT"
        case .wordNet: "Open English WordNet 2025"
        case .wordNetChinese: "Open English WordNet 2025 · Mola 中译"
        case .chineseWordNet: "Chinese Open Wordnet 1.1 · Open English WordNet 2025"
        case .bandReady: "BandReady"
        case .bandReadyLesson: "本词条学习义 · BandReady 英文释义"
        case .lesson: "本词条学习义"
        }
    }

    init(text: String, origin: Origin, englishGloss: String? = nil) {
        self.text = text
        self.origin = origin
        self.englishGloss = englishGloss
    }

    init(from decoder: Decoder) throws {
        var record = try decoder.unkeyedContainer()
        origin = try record.decode(Origin.self)
        text = try record.decode(String.self)
        englishGloss = record.isAtEnd ? nil : try record.decode(String.self)
    }
}

struct VocabularyDefinitionGroup: Decodable, Identifiable, Sendable {
    let partOfSpeech: String
    let senses: [VocabularyDefinitionSense]
    var chineseSummary: String? = nil
    var id: String { partOfSpeech }
}

struct VocabularyGloss: Identifiable, Sendable {
    let partOfSpeech: String
    let text: String
    var id: String { partOfSpeech }

    var abbreviation: String {
        if let part = VocabularyReferencePart(lexicalLabel: partOfSpeech) { return part.abbreviation }
        return switch partOfSpeech {
        case "介词": "prep."
        case "代词": "pron."
        case "连词": "conj."
        case "限定词": "det."
        case "感叹词": "interj."
        case "助动词": "aux."
        case "缩写": "abbr."
        case "数词": "num."
        default: partOfSpeech
        }
    }
}

enum VocabularyDefinitionCatalog {
    private struct Pack: Decodable {
        let version: Int
        let entries: [String: [VocabularyDefinitionGroup]]
    }

    private static let entries: [String: [VocabularyDefinitionGroup]] = {
        let bundle = Bundle.main
        let name = "MolaVocabularyDefinitions"
        guard let url = bundle.url(forResource: name, withExtension: "json", subdirectory: "Resources/ContentPacks")
                ?? bundle.url(forResource: name, withExtension: "json", subdirectory: "ContentPacks")
                ?? bundle.url(forResource: name, withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let pack = try? JSONDecoder().decode(Pack.self, from: data), pack.version == 1 else { return [:] }
        return pack.entries
    }()

    private struct ChineseIndexEntry {
        let text: String
        let shortGlosses: Set<String>
    }

    private static let chineseIndex: [String: ChineseIndexEntry] = {
        let headwords = Dictionary(grouping: VocabularyCatalog.learningEntries, by: { headword($0.text) })
        var index: [String: ChineseIndexEntry] = [:]
        for (head, learningEntries) in headwords {
            guard let groups = entries[head] else { continue }
            let parts = Set(learningEntries.map { part(for: $0) })
            for entry in learningEntries {
                let selectedPart = part(for: entry)
                // Separate learning entries such as lead (guide) and lead (metal) keep their own search hits.
                let relevant = groups.filter { parts.count == 1 || $0.partOfSpeech == selectedPart || !parts.contains($0.partOfSpeech) }
                let senses = relevant.flatMap(\.senses).filter { !$0.isEnglish }.map(\.text)
                    + relevant.compactMap(\.chineseSummary)
                var short = Set<String>()
                for sense in senses {
                    let heading = sense.prefix { !"；。;（(".contains($0) }
                    for term in heading.split(whereSeparator: { "、，,".contains($0) }) where term.count <= 12 {
                        short.insert(String(term))
                    }
                }
                index[entry.id] = ChineseIndexEntry(text: senses.joined(separator: "\n"), shortGlosses: short)
            }
        }
        return index
    }()

    static func chineseMatches(_ term: String) -> (direct: Set<String>, related: Set<String>) {
        guard term.unicodeScalars.contains(where: { (0x3400...0x9fff).contains($0.value) }) else { return ([], []) }
        var direct = Set<String>()
        var related = Set<String>()
        for (id, index) in chineseIndex where index.text.contains(term) {
            if index.shortGlosses.contains(term) { direct.insert(id) }
            else { related.insert(id) }
        }
        return (direct, related)
    }

    static func groups(for entry: VocabularyEntry) -> [VocabularyDefinitionGroup] {
        let part = part(for: entry)
        guard let groups = entries[headword(entry.text)], !groups.isEmpty else {
            return [VocabularyDefinitionGroup(partOfSpeech: part, senses: [.init(text: entry.meaning, origin: .lesson)])]
        }
        if groups.count == 1, let group = groups.first, group.partOfSpeech == part, group.senses.count == 1,
           let source = group.senses.first, source.origin == .bandReady, entry.lexical?.note?.contains(source.text) == true {
            let bilingual = VocabularyDefinitionSense(text: entry.meaning, origin: .bandReadyLesson, englishGloss: source.text)
            return [VocabularyDefinitionGroup(partOfSpeech: part, senses: [bilingual])]
        }
        let preferred = groups.filter { $0.partOfSpeech == part }
        return preferred + groups.filter { $0.partOfSpeech != part }
    }

    private static let homographs = Dictionary(grouping: VocabularyCatalog.learningEntries, by: \.text)
        .filter { $0.value.count > 1 }

    static func lessonLabel(for entry: VocabularyEntry) -> String {
        guard entry.referenceKind == .word else { return entry.meaning }
        let gloss = VocabularyGloss(partOfSpeech: part(for: entry), text: entry.meaning)
        return "\(gloss.abbreviation) \(gloss.text)"
    }

    /// Keep the selected learning sense first. Every additional part uses its own attested gloss.
    static func glosses(for entry: VocabularyEntry) -> [VocabularyGloss] {
        let selected = part(for: entry)
        let groups = entries[headword(entry.text)] ?? []
        var meaning = entry.meaning
        if let first = groups.first(where: { $0.partOfSpeech == selected })?.senses.first,
           first.origin == .wordNetChinese, let separator = first.text.firstIndex(of: "；") {
            let term = String(first.text[..<separator])
            if !meaning.contains(term) { meaning += "；" + term }
        }
        var glosses = [VocabularyGloss(partOfSpeech: selected, text: meaning)]
        for group in groups where group.partOfSpeech != selected && group.partOfSpeech != "其他释义" {
            let related = homographs[entry.text]?.first { part(for: $0) == group.partOfSpeech }
            let text = related?.meaning ?? group.chineseSummary ?? group.senses.first(where: { !$0.isEnglish })?.text
                ?? group.senses.first?.text
            if let text {
                let summary = related == nil ? String(text.prefix { !"；。;".contains($0) }) : text
                glosses.append(VocabularyGloss(partOfSpeech: group.partOfSpeech, text: summary.isEmpty ? text : summary))
            }
        }
        return glosses
    }

    private static func headword(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func part(for entry: VocabularyEntry) -> String {
        // These greetings and exclamations have a generic lesson tag but a matching dictionary tag.
        if entry.lexical?.partOfSpeech == "其他词类",
           ["ah", "bye", "hey", "hi", "oh", "thanks", "wow"].contains(entry.text),
           entries[entry.text]?.contains(where: { $0.partOfSpeech == "感叹词" }) == true {
            return "感叹词"
        }
        return switch entry.referencePart {
        case .noun: "名词"
        case .verb: "动词"
        case .adjective: "形容词"
        case .adverb: "副词"
        case nil: entry.lexical?.partOfSpeech ?? "词条释义"
        }
    }
}
