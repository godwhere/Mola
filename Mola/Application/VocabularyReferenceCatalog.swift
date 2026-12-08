import Foundation

enum VocabularyReferenceKind: String, CaseIterable, Identifiable {
    case word, phrase

    var id: Self { self }
    var title: String { self == .word ? "单词" : "短语" }
}

enum VocabularyReferencePart: String, Decodable {
    case noun = "n", verb = "v", adjective = "a", adverb = "r"

    init?(lexicalLabel: String?) {
        guard let lexicalLabel else { return nil }
        switch lexicalLabel {
        case "副词": self = .adverb
        case "形容词": self = .adjective
        case let label where label.hasPrefix("动词"): self = .verb
        case let label where label.contains("名词"): self = .noun
        default: return nil
        }
    }

    var abbreviation: String {
        switch self {
        case .noun: "n."
        case .verb: "v."
        case .adjective: "adj."
        case .adverb: "adv."
        }
    }
}

extension VocabularyEntry {
    var referenceKind: VocabularyReferenceKind {
        let part = lexical?.partOfSpeech
        if text.split(whereSeparator: \.isWhitespace).count > 1 || part == "短语" || part == "固定搭配" {
            return .phrase
        }
        return .word
    }

    var referencePart: VocabularyReferencePart? { VocabularyReferencePart(lexicalLabel: lexical?.partOfSpeech) }

    var referenceInitial: String {
        let normalized = text.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil).uppercased()
        guard let letter = normalized.first(where: { $0.isLetter }), ("A"..."Z").contains(String(letter)) else {
            return "#"
        }
        return String(letter)
    }

    func referenceIPA(preferredAccent: VocabularyAccent) -> String? {
        guard let lexical, let usage = lexical.usages.first else { return nil }
        return (lexical.pronunciation(accent: preferredAccent, usageID: usage.id) ?? lexical.pronunciations.first)?.displayIPA
    }
}

enum VocabularyReferenceSource: String, CaseIterable, Decodable, Identifiable {
    case ecdict, bandReady, wordnet

    var id: Self { self }

    var title: String {
        switch self {
        case .ecdict: "ECDICT"
        case .bandReady: "BandReady"
        case .wordnet: "Open English WordNet 2025"
        }
    }
}

struct VocabularyReferenceDefinition: Decodable, Identifiable {
    let part: String
    let text: String

    var id: String { "\(part):\(text)" }
    var partOfSpeech: VocabularyReferencePart? { VocabularyReferencePart(rawValue: part) }
}

struct VocabularyReferenceExample: Decodable, Identifiable {
    let source: VocabularyReferenceSource
    let part: String
    let text: String
    let translation: String?

    var id: String { text }
}

struct VocabularyReferenceSupplement: Decodable {
    let ecdict: String?
    let bandReady: VocabularyReferenceDefinition?
    let wordNet: [VocabularyReferenceDefinition]?
    let examples: [VocabularyReferenceExample]?
    let forms: [String: [String]]?
    let base: String?

    func definitions(for entry: VocabularyEntry, source: VocabularyReferenceSource) -> [VocabularyReferenceDefinition] {
        let note = entry.lexical?.note ?? ""
        switch source {
        case .ecdict:
            guard let ecdict, !note.contains("ECDICT 词典参考"), ecdict != entry.meaning else { return [] }
            return [VocabularyReferenceDefinition(part: "", text: ecdict)]
        case .bandReady:
            guard let bandReady, !note.contains(bandReady.text),
                  entry.referencePart == nil || bandReady.partOfSpeech == nil || bandReady.partOfSpeech == entry.referencePart
            else { return [] }
            return [bandReady]
        case .wordnet:
            let senses = wordNet ?? []
            let matching = senses.filter { $0.partOfSpeech == entry.referencePart }
            let other = senses.filter { $0.partOfSpeech != entry.referencePart }
            var seen = Set<String>()
            return Array((matching + other).filter { seen.insert($0.text).inserted }.prefix(4))
        }
    }

    func additionalExamples(for entry: VocabularyEntry) -> [VocabularyReferenceExample] {
        let originals = [entry.example] + (entry.lexical?.usages.map(\.example) ?? [])
        var seen = Set(originals.map(VocabularyReferenceCatalog.sentenceKey))
        return Array((examples ?? []).filter { example in
            let knownPart = VocabularyReferencePart(rawValue: example.part)
            guard entry.referencePart == nil || knownPart == nil || knownPart == entry.referencePart else { return false }
            return seen.insert(VocabularyReferenceCatalog.sentenceKey(example.text)).inserted
        }.prefix(4))
    }
}

struct VocabularyReferenceForm: Identifiable {
    let text: String
    let label: String
    let meaning: String
    let usageID: String?

    var id: String { "\(label):\(text)" }
}

enum VocabularyReferenceCatalog {
    private struct Pack: Decodable {
        let version: Int
        let entries: [String: VocabularyReferenceSupplement]
    }

    private static let entries: [String: VocabularyReferenceSupplement] = {
        let bundle = Bundle.main
        let url = bundle.url(forResource: "MolaVocabularyReference", withExtension: "json", subdirectory: "Resources/ContentPacks")
            ?? bundle.url(forResource: "MolaVocabularyReference", withExtension: "json", subdirectory: "ContentPacks")
            ?? bundle.url(forResource: "MolaVocabularyReference", withExtension: "json")
        guard let url, let data = try? Data(contentsOf: url),
              let pack = try? JSONDecoder().decode(Pack.self, from: data), pack.version == 1 else { return [:] }
        return pack.entries
    }()

    static func supplement(for entry: VocabularyEntry) -> VocabularyReferenceSupplement? { entries[key(entry.text)] }

    private static let allPhrases = VocabularyCatalog.referenceEntries(bookID: nil, matching: "", kind: .phrase)
    private static let phrasesByWord: [String: [VocabularyEntry]] = {
        var index: [String: [VocabularyEntry]] = [:]
        for entry in allPhrases {
            for token in Set(wordTokens(entry.text)) {
                index[token, default: []].append(entry)
            }
        }
        return index
    }()

    static func relatedPhrases(to entry: VocabularyEntry) -> [VocabularyEntry] {
        guard entry.referenceKind == .word, let token = wordTokens(entry.text).first,
              let matches = phrasesByWord[token] else { return [] }
        let startsWithWord = matches.filter { wordTokens($0.text).first == token }
        let other = matches.filter { wordTokens($0.text).first != token }
        var seen = Set<String>()
        return Array((startsWithWord + other).filter { seen.insert(key($0.text)).inserted }.prefix(6))
    }

    static func baseEntries(for entry: VocabularyEntry) -> [VocabularyEntry] {
        guard let base = supplement(for: entry)?.base else { return [] }
        return VocabularyCatalog.referenceEntries(bookID: nil, matching: base, kind: .word).filter {
            key($0.text) == base && wordForms(for: $0).contains(where: { key($0.text) == key(entry.text) })
        }
    }

    static func wordForms(for entry: VocabularyEntry) -> [VocabularyReferenceForm] {
        guard entry.referenceKind == .word, let part = entry.referencePart,
              let supplement = supplement(for: entry), supplement.base == nil, let forms = supplement.forms else { return [] }
        let labels: [(code: String, title: String)]
        switch part {
        case .verb:
            labels = [("p", "过去式"), ("d", "过去分词"), ("i", "现在分词"), ("3", "第三人称单数"), ("present", "现在式")]
        case .noun:
            labels = [("s", "复数")]
        case .adjective:
            labels = [("r", "比较级"), ("t", "最高级")]
        case .adverb:
            return []
        }
        var results = labels.flatMap { code, title in
            (forms[code] ?? []).map { text in
                let usePast = ["p", "d"].contains(code) && key(text) == key(entry.text)
                let usageID = usePast ? entry.lexical?.usages.first(where: { $0.id == "past" })?.id : nil
                return VocabularyReferenceForm(text: text, label: title, meaning: entry.meaning, usageID: usageID)
            }
        }
        if part == .verb, !results.isEmpty {
            results.append(VocabularyReferenceForm(text: "will \(entry.text)", label: "将来表达",
                                                   meaning: "将会（\(entry.meaning)）", usageID: nil))
        }
        return results
    }

    private static func key(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.lowercased().replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func sentenceKey(_ text: String) -> String {
        key(text).trimmingCharacters(in: CharacterSet(charactersIn: ".!?。！？"))
    }

    private static func wordTokens(_ text: String) -> [String] {
        key(text).split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "-" }.map(String.init)
    }
}
