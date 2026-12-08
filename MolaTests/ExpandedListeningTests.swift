import Foundation
import Testing
@testable import Mola

@MainActor
struct ExpandedListeningTests {
    @Test func allPinnedListeningQuestionsHaveUsableAnswersAndCompleteContext() throws {
        let tests = try ImportedLearningCatalog.load().listening
        #expect(tests.count == 48)
        let questions = tests.flatMap { $0.material.questions }
        #expect(questions.count == 535)
        #expect(Set(questions.map(\.id)).count == 535)
        let contexts = questions.compactMap(\.context)
        #expect(contexts.count == 56)
        #expect(contexts.allSatisfy { $0.isValid })
        let maps = contexts.filter { $0.imageName != nil }
        #expect(maps.count == 20)
        #expect(Set(maps.compactMap(\.imageName)).count == 4)
        for context in maps {
            let image = try #require(context.rasterImageURL())
            #expect(image.pathExtension == "png")
            #expect(try Data(contentsOf: image).prefix(8) == Data([137, 80, 78, 71, 13, 10, 26, 10]))
        }
        let tables = contexts.filter { context in
            context.blocks.contains { if case .table = $0 { return true }; return false }
        }
        #expect(tables.count == 27)
        #expect(questions.filter { $0.instruction?.hasPrefix("匹配题") == true }.count == 66)
        #expect(questions.filter { $0.instruction?.hasPrefix("图示位置匹配") == true }.count == 9)
        let numericAllowance = try #require(questions.first { $0.id == "br-ls-t1-p1-q-8" })
        #expect(numericAllowance.rule.accepts(.text("86 pounds")))
        #expect(numericAllowance.instruction?.contains("and/or a number") == true)
        for question in questions {
            #expect(question.rule.accepts(canonicalAnswer(question.rule)))
            switch question.rule {
            case let .choice(answer):
                #expect(question.options.contains { $0.id == answer })
            case let .multiple(answers, _):
                #expect(Set(answers).isSubset(of: Set(question.options.map(\.id))))
            case let .text(accepted, _, _):
                #expect(accepted.allSatisfy { question.rule.accepts(.text($0)) })
            }
        }
    }

    @Test func mapAndTableAnswersRestoreAndRetainContextInReviewWithOnePlayback() throws {
        let test = try #require(ImportedLearningCatalog.load().listening.first { $0.id == "br-ls-06-p2" })
        let first = try #require(test.material.questions.first)
        #expect(first.context?.imageName == "br-lm-museum-floor.svg")
        let owner = UUID()
        let started = Date(timeIntervalSince1970: 1_800_000_000)
        var state = LearningState()
        let id = state.startListeningTest(test, at: started)
        for question in test.material.questions {
            let answer = question.id == first.id ? LearningAnswer.text("incorrect") : canonicalAnswer(question.rule)
            try state.saveListeningDraft(answer, questionID: question.id, runID: id, at: started)
        }
        try state.applyListeningSupport(.play, runID: id, at: started)
        var restored = try JSONDecoder().decode(LearningState.self, from: JSONEncoder().encode(state))
        try restored.validateForRestore(profileID: owner)
        #expect(restored.activeListeningTest?.material == test.material)
        #expect(restored.activeListeningTest?.draftAnswers.count == 10)
        #expect(throws: LearningIssue.self) { try restored.applyListeningSupport(.play, runID: id, at: started) }
        #expect(throws: LearningIssue.self) { try restored.applyListeningSupport(.viewTranscript, runID: id, at: started) }
        try restored.finishTestPlayback(runID: id, at: started.addingTimeInterval(1))
        try restored.submitListening(runID: id, profileID: owner, at: started.addingTimeInterval(2))
        #expect(restored.attempts.count == 10)
        #expect(restored.attempts.filter(\.correct).count == 9)
        let review = try #require(restored.reviewCards.first)
        if case let .listening(material, question) = review.prompt {
            #expect(material == test.material)
            #expect(question == first)
            #expect(question.context?.imageName == "br-lm-museum-floor.svg")
            #expect(material.segments.contains { $0.id == question.segmentID })
        } else { Issue.record("Expected listening review context") }
        let completed = try JSONDecoder().decode(LearningState.self, from: JSONEncoder().encode(restored))
        try completed.validateForRestore(profileID: owner)
        #expect(completed.reviewCards == restored.reviewCards)
    }

    @Test func legacyQuestionsDecodeWithoutContextAndUnsafeContextCannotRestore() throws {
        let original = LearningCatalog.workshop.questions[0]
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        object.removeValue(forKey: "context")
        let decoded = try JSONDecoder().decode(LearningQuestion.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded == original && decoded.context == nil)

        let test = try #require(ImportedLearningCatalog.load().listening.first { $0.id == "br-ls-06-p2" })
        var questions = test.material.questions
        questions[0].context = LearningQuestionContext(text: "A map", imageName: "../../private.png")
        let bad = ListeningMaterial(id: test.material.id, version: test.material.version,
                                    title: test.material.title, subtitle: test.material.subtitle,
                                    audioName: test.material.audioName, duration: test.material.duration,
                                    segments: test.material.segments, questions: questions)
        var state = LearningState()
        _ = state.startListeningTest(ListeningTest(material: bad, rules: test.rules), at: .now)
        #expect(throws: StudyStorageError.self) { try state.validateForRestore(profileID: UUID()) }
    }

    private func canonicalAnswer(_ rule: LearningAnswerRule) -> LearningAnswer {
        switch rule {
        case let .choice(value): .choice(value)
        case let .multiple(values, _): .multiple(values)
        case let .text(values, _, _): .text(values[0])
        }
    }
}
