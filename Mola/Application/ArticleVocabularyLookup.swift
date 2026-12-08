import Foundation
import NaturalLanguage

/// Keeps the article's spelling, punctuation and whitespace intact while linking its English words.
struct ArticleWordText {
    let linkedText: AttributedString
    let words: [String]
    private let tokens: [String]

    private static let wordPattern = try! NSRegularExpression(
        pattern: #"[\p{Latin}][\p{Latin}\p{M}]*(?:['’\-‐‑][\p{Latin}][\p{Latin}\p{M}]*)*"#
    )
    private static let linkBase = URL(string: "mola-article-word://lookup")!

    init(_ text: String) {
        var linked = AttributedString()
        var tokens: [String] = []
        var cursor = text.startIndex
        for match in Self.wordPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            let spelling = String(text[range])
            linked.append(AttributedString(String(text[cursor..<range.lowerBound])))
            var word = AttributedString(spelling)
            word.link = Self.linkBase.appendingPathComponent(String(tokens.count))
            tokens.append(spelling)
            linked.append(word)
            cursor = range.upperBound
        }
        linked.append(AttributedString(String(text[cursor...])))
        self.linkedText = linked
        self.tokens = tokens
        var seen = Set<String>()
        self.words = tokens.filter { seen.insert($0.lowercased()).inserted }
    }

    func word(for link: URL) -> String? {
        guard link.scheme == Self.linkBase.scheme, link.host == Self.linkBase.host,
              let index = Int(link.lastPathComponent), tokens.indices.contains(index) else { return nil }
        return tokens[index]
    }
}

enum ArticleVocabularyLookup {
    private static let headwords = Dictionary(grouping: VocabularyCatalog.learningEntries, by: { key($0.text) })

    // Index only attested forms of the entry's part of speech. A single spelling may have
    // several real readings (e.g. "left" and the past of "leave").
    private static let inflections: [String: [VocabularyEntry]] = {
        var result: [String: [VocabularyEntry]] = [:]
        for entry in VocabularyCatalog.learningEntries where entry.referenceKind == .word {
            let headword = key(entry.text)
            let forms = Set(VocabularyReferenceCatalog.wordForms(for: entry).map { key($0.text) })
            for form in forms where form != headword && !form.contains(" ") {
                result[form, default: []].append(entry)
            }
        }
        return result
    }()

    static func entries(for spelling: String) -> [VocabularyEntry] {
        let word = key(spelling)
        let direct = matches(for: word)
        if !direct.isEmpty { return direct }
        let stem = word.hasSuffix("'s") ? String(word.dropLast(2)) : word
        if stem != word {
            let possessive = matches(for: stem)
            if !possessive.isEmpty { return possessive }
        }
        if let alternate = alternateSpelling(of: stem) {
            let variants = matches(for: alternate)
            if !variants.isEmpty { return variants }
        }
        guard !stem.isEmpty else { return [] }
        let tagger = NLTagger(tagSchemes: [.lemma])
        tagger.string = stem
        let range = stem.startIndex..<stem.endIndex
        tagger.setLanguage(.english, range: range)
        let (tag, tokenRange) = tagger.tag(at: stem.startIndex, unit: .word, scheme: .lemma)
        guard tokenRange == range, let lemma = tag?.rawValue, key(lemma) != stem else { return [] }
        return matches(for: key(lemma))
    }

    private static func matches(for spelling: String) -> [VocabularyEntry] {
        var seen = Set<String>()
        return ((headwords[spelling] ?? []) + (inflections[spelling] ?? [])).filter { seen.insert($0.id).inserted }
    }

    private static func key(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en"))
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‐", with: "-")
            .replacingOccurrences(of: "‑", with: "-")
    }

    private static func alternateSpelling(of word: String) -> String? {
        // Limit replacements to known spelling families; an arbitrary "-or" or "-ise"
        // ending does not imply that a similarly spelled headword has the same meaning.
        let families = [
            ("neighbour", "neighbor"), ("colour", "color"), ("favour", "favor"),
            ("behaviour", "behavior"), ("honour", "honor"), ("labour", "labor"),
            ("flavour", "flavor"), ("centre", "center"), ("metre", "meter"),
            ("organis", "organiz"), ("recognis", "recogniz"), ("realis", "realiz"),
            ("travell", "travel"), ("labell", "label")
        ]
        let endings: Set<String> = ["", "s", "e", "es", "d", "ed", "ing", "er", "ers", "ly", "ite", "ites", "ation", "ations", "hood", "hoods"]
        for (a, b) in families {
            for (source, target) in [(a, b), (b, a)] where word.hasPrefix(source) {
                let ending = String(word.dropFirst(source.count))
                if endings.contains(ending) { return target + ending }
            }
        }
        return nil
    }
}
