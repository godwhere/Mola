import AVFoundation
import XCTest
@testable import Mola

final class LearningTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let learner = UUID()

    func testRulesAcceptOnlyConfiguredSpellingsWordsAndOptionSets() {
        let rule = LearningAnswerRule.text(accepted: ["notebook", "exercise book"], caseSensitive: false, maximumWords: 2)
        XCTAssertTrue(rule.accepts(.text("  EXERCISE\tbook ")))
        XCTAssertFalse(rule.accepts(.text("an exercise book")))
        XCTAssertFalse(rule.accepts(.text("note book")))
        XCTAssertFalse(rule.accepts(.text("notbok")))
        XCTAssertFalse(rule.accepts(.text("notebook.")))
        let digits = LearningCatalog.workshop.questions[1].rule
        XCTAssertTrue(digits.accepts(.text(" Eleven\n")))
        XCTAssertTrue(digits.accepts(.text("11:00")))
        XCTAssertFalse(digits.accepts(.text("11 a.m.")))

        let unordered = LearningAnswerRule.multiple(correctIDs: ["a", "c"], orderMatters: false)
        XCTAssertTrue(unordered.accepts(.multiple(["c", "a"])))
        XCTAssertFalse(unordered.accepts(.multiple(["a", "a"])))
        XCTAssertFalse(unordered.accepts(.multiple(["a", "c", "d"])))
        XCTAssertFalse(LearningAnswerRule.multiple(correctIDs: ["a", "c"], orderMatters: true)
            .accepts(.multiple(["c", "a"])))
    }

    func testLessonRestoresDraftAndCommitsRewardOnlyOnce() throws {
        var state = LearningState()
        let runID = state.startLesson(at: start)
        try advance(&state, runID)
        try state.applyLessonSupport(.play, runID: runID, at: start)
        try state.saveLessonDraft(.choice("Friday"), questionID: "lecture-day", runID: runID)

        var restored = try roundTrip(state)
        XCTAssertEqual(restored.startLesson(at: start), runID)
        XCTAssertEqual(restored.lessonRun?.draftAnswers["lecture-day"], .choice("Friday"))
        XCTAssertNil(restored.lessonRun?.completedAt)

        let first = try restored.submitLessonQuestion(questionID: "lecture-day", runID: runID, profileID: learner, at: start)
        XCTAssertEqual(first.evidence, .independent)
        XCTAssertEqual(first.question.version, 1)
        XCTAssertEqual(first.question.ruleVersion, 1)
        XCTAssertEqual(try restored.submitLessonQuestion(questionID: "lecture-day", runID: runID, profileID: learner, at: start).id, first.id)

        try answerThroughTransfer(&restored, runID: runID)
        let completion = try advance(&restored, runID)
        XCTAssertEqual(completion, try advance(&restored, runID))
        XCTAssertEqual(restored.rewards.count, 1)
        XCTAssertEqual(restored.experience, 10)
        XCTAssertEqual(restored.reviewCards.count, 2)

        let retry = restored.startLesson(at: start.addingTimeInterval(86_400), repeatCompleted: true)
        XCTAssertNotEqual(retry, runID)
        try advance(&restored, retry)
        try stateAnswerCorrect(&restored, runID: retry)
        try answerThroughTransfer(&restored, runID: retry)
        try advance(&restored, retry)
        XCTAssertEqual(restored.completions.count, 2)
        XCTAssertEqual(restored.experience, 10)
    }

    func testLessonChoosesUnseenVariantAcrossEntrypoints() throws {
        var state = LearningState()
        let initial = state.startLesson(at: start)
        let meeting = LearningCatalog.transfers[0]
        XCTAssertEqual(state.lessonRun?.transfer.id, meeting.id)
        _ = state.startListening(material: meeting, mode: .study, at: start, timeLimit: 0)
        try advance(&state, initial)
        try stateAnswerCorrect(&state, runID: initial)
        try answerToTransferStep(&state, runID: initial)
        XCTAssertEqual(state.lessonRun?.transfer.id, LearningCatalog.transfers[1].id)
        XCTAssertEqual(state.lessonRun?.transferPreviouslySeen, false)
        try stateAnswerCorrect(&state, runID: initial)
        XCTAssertEqual(state.attempts.last?.evidence, .independent)
    }

    func testLateProfessionalExposureCannotBeCountedAsIndependent() throws {
        var state = LearningState()
        let lesson = state.startLesson(at: start)
        try advance(&state, lesson)
        try stateAnswerCorrect(&state, runID: lesson)
        try answerToTransferStep(&state, runID: lesson)
        let transfer = try XCTUnwrap(state.lessonRun?.transfer)
        try state.applyLessonSupport(.play, runID: lesson, at: start)
        XCTAssertThrowsError(try state.applyLessonSupport(.play, runID: lesson, at: start))
        XCTAssertThrowsError(try state.applyLessonSupport(.hint, runID: lesson, at: start))

        _ = state.startListening(material: transfer, mode: .timed, at: start, timeLimit: 60)
        let question = try XCTUnwrap(transfer.questions.first)
        try state.saveLessonDraft(correct(for: question), questionID: question.id, runID: lesson)
        let attempted = try state.submitLessonQuestion(questionID: question.id, runID: lesson, profileID: learner, at: start)
        XCTAssertEqual(attempted.evidence, .previouslySeen)
    }

    func testExpiredTimedRunRestoresAndSubmitsOnlyOnce() throws {
        var state = LearningState()
        let material = LearningCatalog.workshop
        let id = state.startListening(material: material, mode: .timed, at: start, timeLimit: 120)
        try state.applyListeningSupport(.play, runID: id, at: start)
        XCTAssertThrowsError(try state.applyListeningSupport(.play, runID: id, at: start))
        XCTAssertThrowsError(try state.applyListeningSupport(.viewTranscript, runID: id, at: start))
        let question = try XCTUnwrap(material.questions.first)
        try state.saveListeningDraft(.choice("Studio Three"), questionID: question.id, runID: id, at: start.addingTimeInterval(10))

        let expired = start.addingTimeInterval(140)
        var restored = try roundTrip(state)
        XCTAssertEqual(restored.listeningRuns.last?.remaining(at: expired), 0)
        XCTAssertThrowsError(try restored.saveListeningDraft(.choice("Studio Five"), questionID: question.id, runID: id, at: expired))
        let submission = try restored.submitListening(runID: id, profileID: learner, at: expired)
        XCTAssertTrue(submission.timeExpired)
        XCTAssertEqual(try restored.submitListening(runID: id, profileID: learner, at: expired).attemptIDs, submission.attemptIDs)
        XCTAssertEqual(restored.attempts.count, 3)
        XCTAssertEqual(restored.attempts.first?.answer, .choice("Studio Three"))
        XCTAssertNil(restored.attempts.last?.answer)
        XCTAssertEqual(restored.reviewCards.count, 1)
    }

    func testTimedClockRollbackRetainsOriginalAnswerAndBoundsSubmissionDate() throws {
        var state = LearningState()
        let material = LearningCatalog.workshop
        let id = state.startListening(material: material, mode: .timed, at: start, timeLimit: 120)
        let answeredAt = start.addingTimeInterval(40)
        let question = try XCTUnwrap(material.questions.first)
        try state.saveListeningDraft(.choice("Studio Five"), questionID: question.id, runID: id, at: answeredAt)
        let rolledBack = start.addingTimeInterval(5)
        let run = try state.submitListening(runID: id, profileID: learner, at: rolledBack)
        XCTAssertTrue(run.clockMovedBackward)
        XCTAssertTrue(run.timeExpired)
        XCTAssertEqual(run.submittedAt, answeredAt)
    }

    func testReviewPreservesOriginalPromptAndDoesNotDuplicateSubmission() throws {
        var state = LearningState()
        let origin = UUID()
        try state.saveExpression(text: "Actually, …", note: "修正刚才的说法", sourceTitle: "录音", sourceActivityID: origin, at: start)
        try state.saveExpression(text: "actually, …", note: "", sourceTitle: "录音", sourceActivityID: origin, at: start)
        XCTAssertEqual(state.expressions.count, 1)
        let expression = try XCTUnwrap(state.expressions.first)
        let card = state.addReview(for: expression, at: start)
        let log = try state.submitReview(cardID: card, expectedRepetitions: 0, answer: .text("Actually"), quality: .hard, at: start)
        XCTAssertEqual(state.reviewCards.first?.dueAt, start.addingTimeInterval(86_400))
        XCTAssertEqual(log.card.originalAttemptID, origin)
        XCTAssertEqual(try state.submitReview(cardID: card, expectedRepetitions: 0, answer: nil, quality: .easy, at: start), log)
        XCTAssertEqual(state.reviewLog.count, 1)
    }

    func testBundledAudioDecodesAndAllSegmentBoundsMatch() throws {
        let imported = try ImportedLearningCatalog.load()
        let importedIDs = Set(imported.listening.map(\.id))
        XCTAssertEqual(LearningCatalog.allMaterials.filter { !importedIDs.contains($0.id) }.count, 15)
        XCTAssertEqual(LearningCatalog.allMaterials.count, 15 + imported.listening.count)
        XCTAssertEqual(Set(LearningCatalog.allMaterials.map(\.id)).count, LearningCatalog.allMaterials.count)
        for material in LearningCatalog.allMaterials {
            let url = try XCTUnwrap(ListeningAudio.sourceURL(material), material.audioName)
            let audio = try AVAudioPlayer(contentsOf: url)
            XCTAssertEqual(audio.duration, material.duration, accuracy: 0.04, material.title)
            XCTAssertTrue(material.segments.allSatisfy { $0.isValid(for: audio.duration) }, material.title)
        }
    }

    func testOldP0SnapshotDecodesAlongsideNewRunsAndKeepsRewardLedger() throws {
        var original = LearningState()
        let correction = original.startLesson(at: start)
        try advance(&original, correction)
        try stateAnswerCorrect(&original, runID: correction)
        try answerThroughTransfer(&original, runID: correction)
        try advance(&original, correction)
        let legacy = original.startListening(material: LearningCatalog.workshop, mode: .timed, at: start, timeLimit: 60)

        let data = try JSONEncoder().encode(original)
        var snapshot = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var persistedLesson = try XCTUnwrap(snapshot["lessonRun"] as? [String: Any])
        persistedLesson["lessonID"] = nil
        snapshot["lessonRun"] = persistedLesson
        snapshot["additionalLessonRuns"] = nil
        let legacyBytes = try JSONSerialization.data(withJSONObject: snapshot)
        var restored = try JSONDecoder().decode(LearningState.self, from: legacyBytes)
        XCTAssertEqual(restored.lessonRun?.catalogID, LearningCatalog.lessonID)
        XCTAssertEqual(restored.completions.first?.id, correction)
        XCTAssertEqual(restored.experience, 10)
        XCTAssertFalse(try XCTUnwrap(restored.listeningRuns.first { $0.id == legacy }).isTest)

        let newTest = LearningCatalog.listeningTests[0]
        let testID = restored.startListeningTest(newTest, at: start)
        XCTAssertNotEqual(legacy, testID)
        XCTAssertTrue(try XCTUnwrap(restored.activeListeningTest).materialPreviouslySeen)
        try restored.validateForRestore(profileID: learner)
    }

    func testEachGuidedLessonCompletesAndResumesIndividually() throws {
        let guided = LearningCatalog.lessons.filter { $0.skill != .correction && $0.skill != .mixed }
        XCTAssertEqual(guided.count, 4)
        var state = LearningState()
        for (offset, lesson) in guided.enumerated() {
            let id = state.startLesson(lesson, at: start.addingTimeInterval(Double(offset)))
            try advance(&state, id)
        }
        XCTAssertEqual(state.lessonRuns.count, guided.count)
        let restored = try roundTrip(state)
        state = restored

        for lesson in guided {
            let run = try XCTUnwrap(state.lessonRun(for: lesson.id))
            XCTAssertEqual(state.startLesson(lesson, at: start), run.id)
            XCTAssertEqual(run.stage, .firstAttempt)
            try answerActiveLessonQuestion(&state, runID: run.id)
            try advance(&state, run.id)
            XCTAssertEqual(state.lessonRun(id: run.id)?.stage, .spotChange)
            try state.applyLessonSupport(.play, runID: run.id, at: start)
            try advance(&state, run.id)
            XCTAssertEqual(state.lessonRun(id: run.id)?.stage, .transfer)
            try answerActiveLessonQuestion(&state, runID: run.id)
            try advance(&state, run.id)
            XCTAssertEqual(state.lessonRun(id: run.id)?.stage, .finish)
        }
        XCTAssertNil(state.latestUnfinishedLesson)
        XCTAssertEqual(state.experience, 40)
        XCTAssertEqual(state.reviewCards.count, 8)
        try state.validateForRestore(profileID: learner)
    }

    func testCombinedReviewPersistsQuestionCursorAndSubmitsFiveIndependentQuestionsTogether() throws {
        let lesson = try XCTUnwrap(LearningCatalog.lessons.last)
        XCTAssertEqual(lesson.skill, .mixed)
        var state = LearningState()
        let id = state.startLesson(lesson, at: start)
        try advance(&state, id)
        try state.applyLessonSupport(.play, runID: id, at: start)
        XCTAssertThrowsError(try state.applyLessonSupport(.viewTranscript, runID: id, at: start))
        XCTAssertThrowsError(try state.applyLessonSupport(.play, runID: id, at: start))
        for (index, question) in lesson.primary.questions.enumerated() {
            try state.selectLessonQuestion(index, runID: id)
            try state.saveLessonDraft(correct(for: question), questionID: question.id, runID: id)
        }
        XCTAssertThrowsError(try state.submitLessonQuestion(
            questionID: lesson.primary.questions[0].id, runID: id, profileID: learner, at: start
        ))
        state = try roundTrip(state)
        XCTAssertEqual(state.lessonRun(id: id)?.cursor, 4)
        XCTAssertTrue(state.attempts.isEmpty)
        let completion = try state.submitCombinedLesson(runID: id, profileID: learner, timeZoneID: "Asia/Shanghai", at: start)
        XCTAssertEqual(completion?.id, id)
        XCTAssertEqual(state.attempts.count, 5)
        XCTAssertTrue(state.attempts.allSatisfy { $0.evidence == .independent && $0.correct })
        XCTAssertEqual(state.reviewCards.count, 5)
        try state.validateForRestore(profileID: learner)
    }

    func testNewTestsEnforcePlaybackAndPreserveInterruptedSubmissionsAndRetestExposure() throws {
        let test = LearningCatalog.listeningTests[1]
        var state = LearningState()
        let id = state.startListeningTest(test, at: start)
        XCTAssertThrowsError(try state.applyListeningSupport(.viewTranscript, runID: id, at: start))
        XCTAssertThrowsError(try state.applyListeningSupport(.hint, runID: id, at: start))
        XCTAssertThrowsError(try state.applyListeningSupport(.adjustPlayback, runID: id, at: start))
        XCTAssertThrowsError(try state.submitListening(runID: id, profileID: learner, at: start, allowIncompleteTimedSubmission: true))
        try state.applyListeningSupport(.play, runID: id, at: start)
        XCTAssertThrowsError(try state.applyListeningSupport(.play, runID: id, at: start))
        XCTAssertThrowsError(try state.submitListening(runID: id, profileID: learner, at: start, allowIncompleteTimedSubmission: true))
        let question = try XCTUnwrap(test.material.questions.first)
        try state.saveListeningDraft(correct(for: question), questionID: question.id, runID: id, at: start)
        let partial = try state.submitListening(runID: id, profileID: learner, at: start, interruption: .audioSession)
        XCTAssertEqual(partial.interruption, .audioSession)
        XCTAssertEqual(state.attempts.filter { $0.answer?.hasContent == true }.count, 1)

        let retry = state.startListeningTest(test, at: start)
        try state.applyListeningSupport(.play, runID: retry, at: start)
        try state.finishTestPlayback(runID: retry, at: start)
        for question in test.material.questions {
            try state.saveListeningDraft(correct(for: question), questionID: question.id, runID: retry, at: start)
        }
        let submitted = try state.submitListening(runID: retry, profileID: learner, at: start)
        XCTAssertTrue(submitted.materialPreviouslySeen)
        XCTAssertEqual(submitted.playbackFinished, true)
        XCTAssertTrue(state.attempts.filter { $0.runID == retry }.allSatisfy { $0.evidence == .previouslySeen && $0.correct })
        try state.validateForRestore(profileID: learner)
    }

    func testRestoreRejectsInvalidIndexAndPlaybackBudget() throws {
        var state = LearningState()
        _ = state.startListeningTest(LearningCatalog.listeningTests[0], at: start)
        state.listeningRuns[0].assistance.playCount = Int.max
        XCTAssertThrowsError(try state.validateForRestore(profileID: learner))
        state.listeningRuns[0].assistance.playCount = 0
        state.listeningRuns[0].questionIndex = -1
        XCTAssertThrowsError(try state.validateForRestore(profileID: learner))
    }

    private func roundTrip(_ state: LearningState) throws -> LearningState {
        try JSONDecoder().decode(LearningState.self, from: JSONEncoder().encode(state))
    }

    @discardableResult
    private func advance(_ state: inout LearningState, _ id: UUID) throws -> LessonCompletion? {
        try state.advanceLesson(runID: id, profileID: learner, timeZoneID: "Asia/Shanghai", at: start)
    }

    private func answerToTransferStep(_ state: inout LearningState, runID: UUID) throws {
        try advance(&state, runID)
        try stateAnswerCorrect(&state, runID: runID)
        try advance(&state, runID)
        try stateAnswerCorrect(&state, runID: runID)
        try advance(&state, runID)
    }

    private func answerThroughTransfer(_ state: inout LearningState, runID: UUID) throws {
        try answerToTransferStep(&state, runID: runID)
        try stateAnswerCorrect(&state, runID: runID)
    }

    private func stateAnswerCorrect(_ state: inout LearningState, runID: UUID) throws {
        let run = try XCTUnwrap(state.lessonRun)
        if run.stage == .firstAttempt || run.stage == .transfer {
            try state.applyLessonSupport(.play, runID: runID, at: start)
        }
        for question in run.stageQuestions {
            try state.saveLessonDraft(correct(for: question), questionID: question.id, runID: runID)
            try state.submitLessonQuestion(questionID: question.id, runID: runID, profileID: learner, at: start)
        }
    }

    private func correct(for question: LearningQuestion) -> LearningAnswer {
        switch question.rule {
        case let .choice(correctID): .choice(correctID)
        case let .multiple(correctIDs, _): .multiple(correctIDs)
        case let .text(accepted, _, _): .text(accepted.first ?? "")
        }
    }

    private func answerActiveLessonQuestion(_ state: inout LearningState, runID: UUID) throws {
        let current = try XCTUnwrap(state.lessonRun(id: runID))
        let question = try XCTUnwrap(current.stageQuestions.first)
        try state.applyLessonSupport(.play, runID: runID, at: start)
        try state.saveLessonDraft(correct(for: question), questionID: question.id, runID: runID)
        try state.submitLessonQuestion(questionID: question.id, runID: runID, profileID: learner, at: start)
    }
}
