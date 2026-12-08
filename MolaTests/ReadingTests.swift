import Foundation
import Testing
@testable import Mola

@MainActor
struct ReadingTests {
    @Test func worksheetPreservesTaskReferencesAndSharedFiguresWithoutDuplicateNumbers() throws {
        let sets = ReadingCatalog.tests
        #expect(sets.first?.referencedParagraphs.isEmpty == true)
        #expect(sets.first(where: { $0.id == "br-rp-a1" })?.referencedParagraphs.isEmpty == true)
        #expect(sets.first(where: { $0.id == "br-rp-ac-09-p3" })?.referencedParagraphs == ["C"])
        let pack = try ImportedLearningCatalog.load()
        for set in pack.reading {
            for question in set.questions {
                let item = question.item
                #expect(item.displayNumber(fallback: -1) > 0)
                #expect(!item.displayPrompt.hasPrefix("原题 "))
                #expect(question.context?.worksheetContext?.imageName == question.context?.imageName)
            }
        }
        #expect(LearningQuestionContext(text: "原题 14–20").worksheetContext == nil)
        #expect(LearningQuestionContext(text: "原题 14\n\n14. ______").worksheetContext?.text == "14. ______")
        #expect(LearningQuestionContext(text: "原题 14", imageName: "map.png").worksheetContext?.imageName == "map.png")
    }

    @Test func catalogPreservesEightOriginalTestsAndAddsValidLocatableImportedTests() throws {
        let sets = ReadingCatalog.tests
        let imported = try ImportedLearningCatalog.load()
        let importedIDs = Set(imported.reading.map(\.id))
        let original = sets.filter { !importedIDs.contains($0.id) }
        #expect(original.count == 8)
        #expect(original.reduce(0) { $0 + $1.questions.count } == 41)
        #expect(sets.count == 8 + imported.reading.count)
        #expect(Set(sets.map(\.id)).isSuperset(of: importedIDs))
        #expect(Set(sets.map(\.id)).count == sets.count)
        for kind in ReadingQuestionKind.allCases {
            #expect(sets.contains { $0.questionKinds.contains(kind) })
            #expect(sets.contains { !$0.questionKinds.contains(kind) })
        }
        for set in sets {
            try set.validateForRestore()
            for question in set.questions {
                #expect(set.contains(question.evidence))
            }
        }
    }

    @Test func distinguishesFalseFromMissingInformationAndAppliesFillLimits() throws {
        let set = try #require(ReadingCatalog.tests.first)
        let falseQuestion = set.questions[0]
        let missingQuestion = set.questions[4]
        let fill = set.questions[2].item.rule

        #expect(falseQuestion.item.rule.accepts(.choice("false")))
        #expect(!falseQuestion.item.rule.accepts(.choice("not-given")))
        #expect(missingQuestion.item.rule.accepts(.choice("not-given")))
        #expect(!missingQuestion.item.rule.accepts(.choice("false")))
        #expect(fill.accepts(.text("  SELF-SERVICE  Machines ")))
        #expect(!fill.accepts(.text("self service machines")))
        #expect(!fill.accepts(.text("self-service machine")))
        #expect(!fill.accepts(.text("the self-service machines")))
    }

    @Test func completeAcademicImportPreservesAllTypesContextsAndOriginalQuestionNumbers() throws {
        let imported = try ImportedLearningCatalog.load().reading
        #expect(imported.count == 34)
        #expect(imported.reduce(0) { $0 + $1.questions.count } == 456)
        #expect(imported.filter { $0.id.hasPrefix("br-") }.count == 30)
        #expect(imported.filter { $0.id.hasPrefix("insight-") }.reduce(0) { $0 + $1.questions.count } == 52)
        for set in imported {
            try set.validateForRestore()
            for question in set.questions {
                let context = try #require(question.context)
                #expect(context.isValid)
                #expect(context.text.contains("原题 "))
                #expect(question.item.prompt.hasPrefix("原题 "))
                #expect(!question.item.prompt.contains("{{gap}}"))
                #expect(!context.text.contains("{{"))
                #expect(set.contains(question.evidence))
                if question.kind == .tableCompletion {
                    #expect(context.blocks.contains { if case .table = $0 { true } else { false } })
                }
                if question.kind == .diagramLabelling {
                    let file = try #require(context.rasterImageURL())
                    #expect(file.pathExtension == "png")
                    #expect(Array(try Data(contentsOf: file).prefix(8)) == [137, 80, 78, 71, 13, 10, 26, 10])
                }
            }
            if set.questions.contains(where: { [.matchingInformation, .matchingHeadings].contains($0.kind) }) {
                #expect(set.referencedParagraphs == Set(set.paragraphs.map(\.id)))
            }
        }
        let headings = imported.flatMap(\.questions).filter { $0.kind == .matchingHeadings }
        #expect(headings.contains { $0.item.options.count == 10 })
        #expect(headings.allSatisfy { !$0.kind.usesTextAnswer })
        let birdsongHeadings = try #require(imported.first { $0.id == "insight-re-p-birdsong-01" })
            .questions.filter { $0.kind == .matchingHeadings }
        #expect(birdsongHeadings.allSatisfy { $0.item.instruction?.contains("可重复使用") == true })
        let opinion = try #require(imported.flatMap(\.questions).first { $0.kind == .yesNoNotGiven })
        #expect(opinion.item.options == ReadingOpinionJudgment.options)
        #expect(!opinion.supports(.choice("true")))
        let insightMissing = imported.filter { $0.id.hasPrefix("insight-") }.flatMap(\.questions)
            .filter { $0.kind == .trueFalseNotGiven && $0.item.rule.accepts(.choice("not-given")) }
        #expect(!insightMissing.isEmpty)
    }

    @Test func importedCompletionDefersFirstAnswerUntilTypingEndsAndKeepsContextAfterRestore() throws {
        let set = try #require(ImportedLearningCatalog.load().reading.first { $0.questions.contains { $0.kind == .tableCompletion } })
        let question = try #require(set.questions.first { $0.kind == .tableCompletion })
        let context = try #require(question.context)
        let started = Date(timeIntervalSinceReferenceDate: 10_000)
        let owner = UUID()
        var state = ReadingState()
        let id = try state.begin(set, profileID: owner, at: started)
        let correct: String
        if case let .text(accepted, _, _) = question.item.rule { correct = try #require(accepted.first) }
        else { throw ReadingTestError.invalidTestSet }
        try state.changeRun(id, at: started.addingTimeInterval(1)) { run in
            try run.setAnswer(.text("1"), questionID: question.id)
            try run.setAnswer(.text(correct), questionID: question.id)
            #expect(run.firstAnswers[question.id] == nil)
            run.rememberAnswer(for: question.id)
            #expect(run.firstAnswers[question.id] == .text(correct))
        }
        let restored = try JSONDecoder().decode(ReadingState.self, from: JSONEncoder().encode(state))
        try restored.validateForRestore(profileID: owner)
        #expect(restored.activeRun?.set.questions.first { $0.id == question.id }?.context == context)
        #expect(restored.activeRun?.firstAnswers[question.id] == .text(correct))
        #expect(!question.supports(.choice("A")))
    }

    @Test func draftRoundTripKeepsPanelParagraphMarkerAndOriginalDeadline() throws {
        let set = try #require(ReadingCatalog.tests.first)
        let paragraph = set.paragraphs[1]
        let marker = try #require(ReadingTextSpan.locate("main reading room", in: paragraph).first)
        let started = Date(timeIntervalSinceReferenceDate: 1_000)
        let profile = UUID()
        var state = ReadingState()
        let id = try state.begin(set, profileID: profile, at: started)

        try state.changeRun(id, at: started.addingTimeInterval(12)) { run in
            run.panel = .questions
            run.passagePosition = paragraph.id
            run.markers.append(marker)
            run.questionIndex = 2
            try run.setAnswer(.text("self-service machines"), questionID: set.questions[2].id)
        }
        let encoded = try JSONEncoder().encode(state)
        let restored = try JSONDecoder().decode(ReadingState.self, from: encoded)
        try restored.validateForRestore(profileID: profile)

        let run = try #require(restored.activeRun)
        #expect(run.id == id)
        #expect(run.panel == .questions)
        #expect(run.questionIndex == 2)
        #expect(run.passagePosition == paragraph.id)
        #expect(run.markers == [marker])
        #expect(run.draftAnswers[set.questions[2].id] == .text("self-service machines"))
        #expect(run.remaining(at: started.addingTimeInterval(90)) == Double(set.limitSeconds - 90))
        #expect(run.terminalReason(at: started.addingTimeInterval(5)) == .interrupted)
        #expect(run.terminalReason(at: startPlusLimit(started, set)) == .timedOut)
    }

    @Test func timeoutCommitsOneVersionedAttemptAndOneCardPerMiss() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MolaReading-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = try StudyMediaFiles(root: directory, cacheDirectory: directory.appendingPathComponent("Cache"))
        let repo = try SwiftDataStudyRepository(url: directory.appendingPathComponent("Personal.store"))
        let initialStore = try StudyStore(repository: repo, files: files)
        let set = try #require(ReadingCatalog.tests.first)
        let started = Date(timeIntervalSinceReferenceDate: 1_000)
        let id = try ReadingUseCases.beginTest(set, in: initialStore, at: started)
        let first = set.questions[0]

        try ReadingUseCases.change(id, in: initialStore, at: started.addingTimeInterval(3)) {
            try $0.setAnswer(.choice("true"), questionID: first.id)
        }
        try ReadingUseCases.change(id, in: initialStore, at: started.addingTimeInterval(15)) {
            try $0.setAnswer(.choice("false"), questionID: first.id)
        }
        let reopened = try StudyStore(repository: repo, files: files)
        let now = startPlusLimit(started, set)
        let submitted = try ReadingUseCases.submitIfDue(in: reopened, at: now)
        let result = try #require(submitted)
        #expect(result.id == id)
        #expect(result.score == 1)
        #expect(result.completion == .timedOut)
        #expect(result.elapsedSeconds == set.limitSeconds)
        #expect(result.run.firstAnswers[first.id] == .choice("true"))
        #expect(result.run.draftAnswers[first.id] == .choice("false"))
        #expect(reopened.state.reading.activeRun == nil)
        #expect(reopened.state.activity.map(\.id) == [id])
        #expect(reopened.state.activity.first?.scope == .test)
        #expect(reopened.state.learning.reviewCards.count == set.questions.count - 1)
        #expect(reopened.state.learning.reviewCards.allSatisfy { $0.originalAttemptID == id })

        _ = try ReadingUseCases.submit(id, in: reopened, at: now)
        #expect(reopened.state.activity.count == 1)

        let revised = ReadingTestSet(id: set.id, version: set.version + 1, title: "Later Edit", summary: set.summary,
                                     difficulty: set.difficulty, limitSeconds: set.limitSeconds,
                                     paragraphs: set.paragraphs, questions: set.questions)
        _ = try ReadingUseCases.beginTest(revised, in: reopened, at: now)
        #expect(reopened.state.reading.activeRun?.previouslySeen == true)
        #expect(reopened.state.reading.attempts.first?.run.set.version == set.version)
        #expect(reopened.state.reading.attempts.first?.score == 1)
        try reopened.state.reading.validateForRestore(profileID: reopened.state.profile.id)
    }

    @Test func preservesExactGraphemesAndRejectsMismatchedRanges() throws {
        let paragraph = ReadingParagraph(id: "p1", text: "A 🧩 piece and another 🧩.")
        let spans = ReadingTextSpan.locate("🧩", in: paragraph)
        #expect(spans.count == 2)
        let first = try #require(spans.first)
        #expect(first.endUTF16 - first.startUTF16 == 2)
        let bad = ReadingTextSpan(paragraphID: "p1", startUTF16: first.startUTF16 + 1,
                                  endUTF16: first.endUTF16, excerpt: "🧩")
        #expect(bad.range(in: paragraph) == nil)
        #expect(first.range(in: ReadingParagraph(id: "p2", text: paragraph.text)) == nil)
    }

    private func startPlusLimit(_ date: Date, _ set: ReadingTestSet) -> Date {
        date.addingTimeInterval(Double(set.limitSeconds))
    }
}
