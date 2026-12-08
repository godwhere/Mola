import Foundation
import Testing
@testable import Mola

@MainActor
struct ImportedLearningContentTests {
    @Test func completePackProvidesBothSourceBooksAndTraceableLearningFields() throws {
        let pack = try ImportedLearningCatalog.load()
        #expect(pack.vocabulary.count == 8_425)
        #expect(Set(pack.vocabulary.map(\.id)).count == 8_425)
        // Corrected headwords can retain distinct source usages and progress IDs.
        #expect(pack.vocabulary.first { $0.id == "br-med-bias" }?.text == "bias")
        #expect(pack.vocabulary.first { $0.id == "br-crm-law-abiding" }?.text == "law-abiding")
        #expect(pack.vocabulary.first { $0.id == "br-vocab-ox-before" }?.lexical?.partOfSpeech == "连词")
        #expect(pack.vocabulary.first { $0.id == "br-vocab-ox-off" }?.lexical?.partOfSpeech == "副词")
        #expect(VocabularySettings().bookID == "ielts-core-1000")
        #expect(Set(VocabularyCatalog.entries(settings: VocabularySettings()).map(\.id)) == Set(pack.vocabulary.map(\.id)))
        let themedIDs = pack.themes.flatMap(\.entryIDs)
        #expect(themedIDs.count == 8_425)
        #expect(Set(themedIDs) == Set(pack.vocabulary.map(\.id)))
        let ecdict = try #require(pack.vocabularyBooks.first { $0.id == "ecdict-ielts-all" })
        let bandReady = try #require(pack.vocabularyBooks.first { $0.id == "bandready-vocabulary" })
        #expect(ecdict.entryIDs.count == 5_040)
        #expect(bandReady.entryIDs.count == 4_994)
        #expect(Set(ecdict.entryIDs).intersection(bandReady.entryIDs).count == 1_609)
        for book in [ecdict, bandReady] {
            var settings = VocabularySettings()
            settings.bookID = book.id
            #expect(Set(VocabularyCatalog.entries(settings: settings).map(\.id)) == Set(book.entryIDs))
            for theme in VocabularyCatalog.themes(forBookID: book.id) {
                settings.themeID = theme.id
                let expected = Set(theme.entryIDs).intersection(book.entryIDs)
                #expect(Set(VocabularyCatalog.entries(settings: settings).map(\.id)) == expected)
            }
        }
        for theme in pack.themes {
            var settings = VocabularySettings()
            settings.themeID = theme.id
            #expect(Set(VocabularyCatalog.entries(settings: settings).map(\.id)) == Set(theme.entryIDs))
        }
        for entry in pack.vocabulary {
            let detail = try #require(entry.lexical)
            #expect(detail.isValid)
            #expect(hasChinese(entry.meaning) && hasChinese(entry.translation))
            #expect(!entry.meaning.contains("⟦ZH:") && !entry.translation.contains("⟦ZH:"))
            #expect(!entry.example.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(detail.contentSource.contains("ECDICT") || detail.contentSource.contains("BandReady"))
            #expect(ImportedLearningCatalog.source(for: entry.id)?.isEmpty == false)
            #expect(detail.usages.count == 1)
            #expect(Set(detail.exercise.choices.map(\.text)).count == 4)
            #expect(detail.exercise.choices.first { $0.id == detail.exercise.answerID }?.text == entry.meaning)
            for accent in VocabularyAccent.allCases {
                let pronunciation = try #require(detail.pronunciation(accent: accent, usageID: "default"))
                #expect(!pronunciation.ipa.isEmpty && !pronunciation.source.isEmpty)
            }
        }
        let ids = pack.reading.map(\.id) + pack.listening.map(\.id) + pack.writing.map(\.id) + pack.speaking.map(\.id)
        #expect(ids.contains { $0.hasPrefix("br-") } && ids.contains { $0.hasPrefix("insight-") })
        for id in ids {
            let source = try #require(ImportedLearningCatalog.source(for: id))
            if id.hasPrefix("insight-") {
                #expect(source.contains("IELTS Insight by kedamano") && source.contains("CC BY-NC 4.0"))
            } else {
                #expect(source.contains("BandReady") && source.contains("CC0"))
            }
        }
    }

    @Test func everyImportedReadingSetCanAnswerAndRestoreWithExactEvidence() throws {
        let pack = try ImportedLearningCatalog.load()
        #expect(!pack.reading.isEmpty)
        let profile = UUID()
        let started = Date(timeIntervalSince1970: 1_800_000_000)
        for set in pack.reading {
            try set.validateForRestore()
            var state = ReadingState()
            let runID = try state.begin(set, profileID: profile, at: started)
            for question in set.questions {
                let answer = canonicalAnswer(question.item.rule)
                #expect(question.supports(answer) && question.item.rule.accepts(answer))
                #expect(set.contains(question.evidence))
                try state.changeRun(runID, at: started.addingTimeInterval(1)) { run in
                    try run.setAnswer(answer, questionID: question.id)
                }
            }
            let restored = try JSONDecoder().decode(ReadingState.self, from: JSONEncoder().encode(state))
            try restored.validateForRestore(profileID: profile)
            #expect(restored.activeRun?.answeredCount == set.questions.count)
            #expect(restored.activeRun?.set == set)
        }
    }

    @Test func importedListeningAnswersAndMeasuredSegmentsSurviveRestore() throws {
        let pack = try ImportedLearningCatalog.load()
        #expect(!pack.listening.isEmpty)
        let started = Date(timeIntervalSince1970: 1_800_000_000)
        for test in pack.listening {
            let material = test.material
            #expect(material.duration > 1 && Double(test.rules.durationSeconds) > material.duration)
            #expect(material.segments.allSatisfy { $0.isValid(for: material.duration) })
            for (left, right) in zip(material.segments, material.segments.dropFirst()) {
                #expect(left.end <= right.start)
            }
            var state = LearningState()
            let runID = state.startListeningTest(test, at: started)
            for question in material.questions {
                let answer = canonicalAnswer(question.rule)
                #expect(question.rule.accepts(answer))
                switch question.rule {
                case let .choice(correct):
                    #expect(question.options.contains { $0.id == correct })
                case let .multiple(correct, _):
                    #expect(Set(correct).isSubset(of: Set(question.options.map(\.id))))
                case let .text(accepted, _, _):
                    #expect(!accepted.isEmpty && accepted.allSatisfy { question.rule.accepts(.text($0)) })
                }
                try state.saveListeningDraft(answer, questionID: question.id, runID: runID, at: started.addingTimeInterval(1))
            }
            let restored = try JSONDecoder().decode(LearningState.self, from: JSONEncoder().encode(state))
            try restored.validateForRestore(profileID: UUID())
            #expect(restored.activeListeningTest?.draftAnswers.count == material.questions.count)
            #expect(restored.activeListeningTest?.material == material)
        }
    }

    @Test func importedWritingAndAllSpeakingPartsRemainUsableAfterRestore() throws {
        let pack = try ImportedLearningCatalog.load()
        #expect(!pack.writing.isEmpty && !pack.speaking.isEmpty)
        #expect(Set(pack.writing.map(\.title)).count == pack.writing.count)
        for kind in [SpeakingTaskKind.part1, .part2, .part3] {
            let titles = pack.speaking.filter { $0.kind == kind }.map(\.cue.title)
            #expect(Set(titles).count == titles.count)
        }
        #expect(pack.writing.contains { $0.id.hasPrefix("insight-") && $0.exampleParagraph.isEmpty })
        let owner = UUID()
        let started = Date(timeIntervalSince1970: 1_800_000_000)
        var state = WritingState()
        for task in pack.writing {
            #expect(task.isValid)
            state.drafts.append(WritingDraft(id: UUID(), ownerID: owner, task: task, previousID: nil,
                                            startedAt: started, deadline: started.addingTimeInterval(Double(task.timeLimit)),
                                            changedAt: started, input: WritingInput()))
        }
        let restored = try JSONDecoder().decode(WritingState.self, from: JSONEncoder().encode(state))
        try restored.validateForRestore(profileID: owner)
        #expect(restored.drafts.count == pack.writing.count)
        #expect(pack.speaking.contains { $0.kind == .part2 && $0.cue.points.count == 3 })
        for task in pack.speaking {
            #expect((3...task.kind.maximumQuestions).contains(task.cue.points.count))
            #expect(!task.cue.prompt.isEmpty && !task.cue.title.isEmpty)
            #expect(task.cue.points.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            let cue = try JSONDecoder().decode(SpeakingCue.self, from: JSONEncoder().encode(task.cue))
            #expect(cue == task.cue)
        }
    }

    private func canonicalAnswer(_ rule: LearningAnswerRule) -> LearningAnswer {
        switch rule {
        case let .choice(id): .choice(id)
        case let .multiple(ids, _): .multiple(ids)
        case let .text(accepted, _, _): .text(accepted.first ?? "")
        }
    }

    private func hasChinese(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
    }
}
