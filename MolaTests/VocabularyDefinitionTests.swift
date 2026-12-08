import Foundation
import Testing
@testable import Mola

struct VocabularyDefinitionTests {
    @Test func everyLearningEntryHasDistinctOfflineSenses() {
        let words = VocabularyCatalog.learningEntries
        #expect(words.count == 8_450)
        #expect(Set(words.map(\.text)).count == 8_434)
        var invalid: [String] = []
        for word in words {
            let groups = VocabularyDefinitionCatalog.groups(for: word)
            if word.meaning.isEmpty || groups.isEmpty || Set(groups.map(\.id)).count != groups.count || groups.contains(where: { group in
                group.senses.isEmpty || Set(group.senses.map(\.id)).count != group.senses.count
                    || group.senses.contains { $0.text.isEmpty || $0.source.isEmpty }
            }) { invalid.append(word.id) }
        }
        #expect(invalid.isEmpty)
    }

    @Test func commonWordsExposeSeparateSourceMatchedMeanings() throws {
        let references = [
            ("read", ["阅读；", "朗读；", "读取；", "读物；"]),
            ("set", ["一套；", "集合；", "设定；", "固定的；"]),
            ("run", ["经营；", "运行；", "流动；", "赛跑；"]),
            ("book", ["书；", "账簿；", "预订；"]),
            ("bank", ["银行；", "河岸；", "把钱存入银行账户"]),
            ("address", ["地址；", "演说；", "处理；", "寻址；"]),
            ("charge", ["费用；", "指控；", "电荷；", "给电池充电"])
        ]
        for (head, labels) in references {
            let word = try #require(VocabularyCatalog.learningEntries.first { $0.text == head })
            let groups = VocabularyDefinitionCatalog.groups(for: word)
            let senses = groups.flatMap(\.senses)
            #expect(groups.count >= 2)
            for label in labels {
                let sense = try #require(senses.first { $0.text.hasPrefix(label) })
                #expect(sense.origin == .wordNetChinese && sense.englishGloss?.isEmpty == false)
            }
        }
        let verb = try #require(VocabularyCatalog.entry(id: "lead-guide"))
        let noun = try #require(VocabularyCatalog.entry(id: "lead-metal"))
        #expect(VocabularyDefinitionCatalog.groups(for: verb).first?.partOfSpeech == "动词")
        #expect(VocabularyDefinitionCatalog.groups(for: noun).first?.partOfSpeech == "名词")
        #expect(verb.example != noun.example && noun.meaning.contains("铅"))
        let phrase = try #require(VocabularyCatalog.learningEntries.first { $0.text == "a balanced approach" })
        let single = VocabularyDefinitionCatalog.groups(for: phrase).flatMap(\.senses)
        #expect(single.count == 1)
        #expect(single.first?.text == phrase.meaning && single.first?.origin == .bandReadyLesson)
        #expect(single.first?.englishGloss == "a way of dealing with something that gives fair weight to each side")
    }

    @Test func compactGlossesPreserveEveryKnownPartAndTheCurrentLearningMeaning() throws {
        var invalid: [String] = []
        for word in VocabularyCatalog.learningEntries where word.referenceKind == .word {
            let glosses = VocabularyDefinitionCatalog.glosses(for: word)
            let parts = Set(glosses.map(\.id))
            let expected = Set(VocabularyDefinitionCatalog.groups(for: word).map(\.id)).subtracting(["其他释义"])
            if !parts.isSuperset(of: expected) || parts.count != glosses.count ||
                glosses.first?.text.hasPrefix(word.meaning) != true ||
                glosses.contains(where: { $0.abbreviation.isEmpty || $0.text.isEmpty }) {
                invalid.append(word.id)
            }
        }
        #expect(invalid.isEmpty)
        let bank = try #require(VocabularyCatalog.entry(id: "ecdict-ielts-bank"))
        let glosses = VocabularyDefinitionCatalog.glosses(for: bank)
        #expect(glosses.map(\.abbreviation) == ["n.", "v."])
        #expect(glosses.map(\.text) == ["河岸；银行", "把钱存入银行账户"])
        let light = try #require(VocabularyCatalog.learningEntries.first { $0.text == "light" })
        #expect(Set(VocabularyDefinitionCatalog.glosses(for: light).map(\.abbreviation)) == ["n.", "v.", "adj.", "adv."])
        for (word, abbreviation) in [("of", "prep."), ("thanks", "interj.")] {
            let entry = try #require(VocabularyCatalog.learningEntries.first { $0.text == word })
            #expect(VocabularyDefinitionCatalog.glosses(for: entry).first?.abbreviation == abbreviation)
        }
        let noun = try #require(VocabularyCatalog.entry(id: "record-noun"))
        let verb = try #require(VocabularyCatalog.entry(id: "record-verb"))
        #expect(VocabularyDefinitionCatalog.lessonLabel(for: noun) == "n. 记录；记载")
        #expect(VocabularyDefinitionCatalog.lessonLabel(for: verb) == "v. 记录；录制")
        let verbParts = VocabularyDefinitionCatalog.glosses(for: verb)
        #expect(verbParts.first?.text == verb.meaning)
        #expect(verbParts.first { $0.partOfSpeech == "名词" }?.text == noun.meaning)
        #expect(VocabularyDefinitionCatalog.glosses(for: noun).first?.text == noun.meaning)
    }

    @Test func chineseSearchFindsAdditionalSensesAndRespectsSeparateLearningEntries() throws {
        let bank = try #require(VocabularyCatalog.learningEntries.first { $0.text == "bank" })
        #expect(bank.meaning == "河岸")
        #expect(VocabularyDefinitionCatalog.chineseMatches("银行").direct.contains(bank.id))
        #expect(VocabularyCatalog.referenceEntries(bookID: nil, matching: "银行").prefix(10).contains { $0.id == bank.id })
        #expect(VocabularyCatalog.referenceEntries(bookID: nil, matching: "bank").first?.id == bank.id)
        #expect(VocabularyCatalog.referenceEntries(bookID: "ielts-foundation", matching: "铅").map(\.id) == ["lead-metal"])
        #expect(VocabularyDefinitionCatalog.chineseMatches("river").related.isEmpty)
    }
}
