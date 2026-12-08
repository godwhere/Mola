import XCTest
@testable import Mola

final class GrammarTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let learner = UUID()

    func testCatalogProvidesEveryCategoryAndPreservesValidOriginalLessons() throws {
        let pack = try ImportedGrammarCatalog.load()
        let importedIDs = Set(pack.lessons.map(\.id))
        let originals = GrammarCatalog.lessons.filter { !importedIDs.contains($0.id) }
        XCTAssertEqual(originals.count, 12)
        XCTAssertEqual(originals.flatMap(\.questions).count, 36)
        XCTAssertEqual(GrammarCatalog.lessons.count, 72)
        XCTAssertEqual(Set(GrammarCatalog.lessons.map(\.category)), Set(GrammarCategory.allCases))
        XCTAssertEqual(Set(GrammarCatalog.lessons.map(\.id)).count, GrammarCatalog.lessons.count)
        XCTAssertTrue(GrammarCatalog.lessons.allSatisfy(\.isValid))
        XCTAssertEqual(Set(GrammarCatalog.lessons.flatMap(\.questions).map(\.id)).count, 336)
        XCTAssertTrue(GrammarCatalog.matching(search: "have/has", difficulty: nil).contains { $0.id == "past-vs-present-perfect" })
        XCTAssertTrue(GrammarCatalog.matching(search: "", difficulty: .extending).allSatisfy { $0.difficulty == .extending })
    }

    func testShortAndFullKeepSeparateRunsButShareKnowledgeProgress() throws {
        let lesson = GrammarCatalog.lessons[0]
        var state = GrammarState()
        let short = try state.begin(lesson, mode: .short, profileID: learner, at: start)
        let full = try state.begin(lesson, mode: .full, profileID: learner, at: start)
        XCTAssertNotEqual(short, full)
        XCTAssertEqual(state.run(id: short)?.questionIDs.count, 2)
        XCTAssertEqual(state.run(id: full)?.questionIDs.count, 3)
        XCTAssertEqual(state.status(for: lesson.id, at: start), .inProgress)

        try complete(&state, runID: short)
        XCTAssertEqual(state.run(id: full)?.responses.count, 0)
        XCTAssertNil(state.run(id: full)?.completedAt)
        XCTAssertEqual(state.status(for: lesson.id, at: start), .inProgress)
        try complete(&state, runID: full)
        XCTAssertEqual(state.status(for: lesson.id, at: start.addingTimeInterval(60)), .practiced)
        XCTAssertEqual(state.runs.filter { $0.completedAt != nil }.count, 2)
        try state.validateForRestore(profileID: learner)
    }

    func testDraftHintFirstAnswerAndMigrationTextSurviveRestore() throws {
        let lesson = GrammarCatalog.lessons[0]
        var state = GrammarState()
        let id = try state.begin(lesson, mode: .short, profileID: learner, at: start)
        try state.beginExercises(runID: id)
        let first = lesson.questions[0]
        try state.select(first.correctOptionID, questionID: first.id, runID: id)
        try state.useSupport(questionID: first.id, runID: id, explanation: true)

        state = try roundTrip(state)
        XCTAssertEqual(try state.begin(lesson, mode: .short, profileID: learner, at: start.addingTimeInterval(10)), id)
        XCTAssertEqual(state.run(id: id)?.selections[first.id], first.correctOptionID)
        let answer = try state.submitAnswer(questionID: first.id, runID: id, at: start.addingTimeInterval(11))
        XCTAssertTrue(answer.assisted)
        XCTAssertEqual(try state.submitAnswer(questionID: first.id, runID: id, at: start.addingTimeInterval(12)), answer)
        try state.advance(questionID: first.id, runID: id)
        try state.advance(questionID: first.id, runID: id)
        XCTAssertEqual(state.run(id: id)?.questionIndex, 1)
        let second = lesson.questions[1]
        try state.select(second.correctOptionID, questionID: second.id, runID: id)
        try state.submitAnswer(questionID: second.id, runID: id, at: start.addingTimeInterval(13))
        try state.advance(questionID: second.id, runID: id)
        try state.saveTransfer("My sister walks to work.", runID: id)
        try state.showTransferReference(runID: id)
        state = try roundTrip(state)
        XCTAssertEqual(state.run(id: id)?.stage, .transfer)
        XCTAssertEqual(state.run(id: id)?.transferText, "My sister walks to work.")
        XCTAssertTrue(try XCTUnwrap(state.run(id: id)).transferReferenceViewed)
        try state.validateForRestore(profileID: learner)
    }

    func testCheckedFirstAnswerCannotBeChangedOrRetrospectivelyMarkedAssisted() throws {
        let lesson = GrammarCatalog.lessons[0]
        var state = GrammarState()
        let id = try state.begin(lesson, mode: .full, profileID: learner, at: start)
        try state.beginExercises(runID: id)
        let question = lesson.questions[0]
        let wrong = try XCTUnwrap(question.options.first { $0.id != question.correctOptionID }).id
        try state.select(wrong, questionID: question.id, runID: id)
        let answer = try state.submitAnswer(questionID: question.id, runID: id, at: start)
        XCTAssertFalse(answer.assisted)
        XCTAssertThrowsError(try state.select(question.correctOptionID, questionID: question.id, runID: id))
        try state.useSupport(questionID: question.id, runID: id, explanation: false)
        XCTAssertEqual(state.run(id: id)?.response(for: question.id), answer)
        XCTAssertEqual(state.run(id: id)?.hintQuestionIDs, [])
    }

    func testCompletionIsIdempotentAndOnlyIndependentCorrectAnswersResolveReview() throws {
        let lesson = GrammarCatalog.lessons[0]
        var state = GrammarState()
        let missed = lesson.questions[2].id
        let full = try state.begin(lesson, mode: .full, profileID: learner, at: start)
        try complete(&state, runID: full, wrong: [missed])
        XCTAssertEqual(state.dueCards(at: start.addingTimeInterval(60)).count, 1)
        XCTAssertEqual(state.status(for: lesson.id, at: start.addingTimeInterval(60)), .due)
        let card = try XCTUnwrap(state.reviews.first)
        _ = try state.finish(runID: full, at: start.addingTimeInterval(1_000))
        XCTAssertEqual(state.reviews.count, 1)
        XCTAssertEqual(state.reviews.first?.dueAt, card.dueAt)

        // A short practice of other questions must not clear an unseen mistake.
        let short = try state.begin(lesson, mode: .short, profileID: learner, at: start.addingTimeInterval(100))
        try complete(&state, runID: short, at: start.addingTimeInterval(101))
        XCTAssertEqual(state.reviews.first?.questionIDs, [missed])

        let assisted = try state.begin(lesson, mode: .review, profileID: learner, questionIDs: [missed], at: start.addingTimeInterval(200))
        try complete(&state, runID: assisted, supported: [missed], at: start.addingTimeInterval(201))
        XCTAssertEqual(state.reviews.first?.questionIDs, [missed])
        XCTAssertNil(state.reviews.first?.resolvedAt)

        let independent = try state.begin(lesson, mode: .review, profileID: learner, questionIDs: [missed], at: start.addingTimeInterval(300))
        try complete(&state, runID: independent, at: start.addingTimeInterval(301))
        XCTAssertTrue(state.dueCards(at: start.addingTimeInterval(1_000)).isEmpty)
        XCTAssertEqual(state.reviews.first?.id, card.id)
        XCTAssertEqual(state.reviews.first?.questionIDs, [])
        XCTAssertNotNil(state.reviews.first?.resolvedAt)
        XCTAssertEqual(state.run(id: full)?.response(for: missed)?.optionID,
                       lesson.questions[2].options.first { $0.id != lesson.questions[2].correctOptionID }?.id)
        try state.validateForRestore(profileID: learner)
    }

    func testPartialCloudPayloadDefaultsAndRestoreRejectsInvalidEvidence() throws {
        let empty = try JSONDecoder().decode(GrammarState.self, from: Data("{}".utf8))
        XCTAssertTrue(empty.runs.isEmpty)
        XCTAssertTrue(empty.reviews.isEmpty)
        let lesson = GrammarCatalog.lessons[0]
        var state = GrammarState()
        let id = try state.begin(lesson, mode: .short, profileID: learner, at: start)
        XCTAssertThrowsError(try state.finish(runID: id, at: start))
        try state.validateForRestore(profileID: learner)
        XCTAssertThrowsError(try state.validateForRestore(profileID: UUID()))
        state.runs[0].selections["unknown-question"] = "option-0"
        XCTAssertThrowsError(try state.validateForRestore(profileID: learner))
    }

    func testConcurrentDevicesMergeMissesEvenWhenOneReviewCacheWinsTheUpsert() throws {
        let lesson = GrammarCatalog.lessons[0]
        let firstID = lesson.questions[0].id
        let secondID = lesson.questions[1].id
        var firstDevice = GrammarState()
        var secondDevice = GrammarState()
        let firstRun = try firstDevice.begin(lesson, mode: .review, profileID: learner, questionIDs: [firstID], at: start)
        let secondRun = try secondDevice.begin(lesson, mode: .review, profileID: learner, questionIDs: [secondID], at: start)
        try complete(&firstDevice, runID: firstRun, wrong: [firstID])
        try complete(&secondDevice, runID: secondRun, wrong: [secondID])
        XCTAssertEqual(firstDevice.reviews.first?.id, secondDevice.reviews.first?.id)

        var merged = firstDevice
        merged.runs.append(contentsOf: secondDevice.runs)
        // Only the first device's mutable cache survived; both source runs survived.
        XCTAssertEqual(merged.reviews.first?.questionIDs, [firstID])
        XCTAssertEqual(merged.dueCards(at: start.addingTimeInterval(60)).first?.questionIDs, [firstID, secondID])
        merged.reconcileReviews()
        XCTAssertEqual(merged.reviews.count, 1)
        XCTAssertEqual(merged.reviews.first?.questionIDs, [firstID, secondID])
        XCTAssertEqual(merged.runs.count, 2)
        try merged.validateForRestore(profileID: learner)

        let retry = try merged.begin(lesson, mode: .review, profileID: learner, questionIDs: [firstID, secondID], at: start.addingTimeInterval(100))
        try complete(&merged, runID: retry, at: start.addingTimeInterval(101))
        XCTAssertTrue(merged.dueCards(at: start.addingTimeInterval(200)).isEmpty)
        // A late old cache must not resurrect mistakes answered correctly afterwards.
        merged.reviews = firstDevice.reviews
        merged.reconcileReviews()
        XCTAssertTrue(merged.dueCards(at: start.addingTimeInterval(200)).isEmpty)
        XCTAssertEqual(merged.runs.count, 3)
    }

    func testLegacyDuplicateCardsBecomeOneCardAndCanBeFullyResolved() throws {
        let lesson = GrammarCatalog.lessons[0]
        let firstID = lesson.questions[0].id
        let secondID = lesson.questions[1].id
        var state = GrammarState()
        state.reviews = [
            GrammarReviewCard(id: UUID(), lesson: lesson, questionIDs: [firstID], sourceRunID: UUID(), dueAt: start),
            GrammarReviewCard(id: UUID(), lesson: lesson, questionIDs: [secondID], sourceRunID: UUID(), dueAt: start)
        ]
        state.reconcileReviews()
        XCTAssertEqual(state.reviews.count, 1)
        XCTAssertEqual(state.reviews.first?.questionIDs, [firstID, secondID])
        let retry = try state.begin(lesson, mode: .review, profileID: learner, questionIDs: [firstID, secondID], at: start.addingTimeInterval(100))
        try complete(&state, runID: retry, at: start.addingTimeInterval(101))
        XCTAssertTrue(state.dueCards(at: start.addingTimeInterval(200)).isEmpty)
        XCTAssertEqual(state.reviews.count, 1)
        try state.validateForRestore(profileID: learner)
    }

    func testEqualTimeConflictingEvidenceKeepsTheQuestionDue() throws {
        let lesson = GrammarCatalog.lessons[0]
        let questionID = lesson.questions[0].id
        var firstDevice = GrammarState()
        var secondDevice = GrammarState()
        let firstRun = try firstDevice.begin(lesson, mode: .review, profileID: learner, questionIDs: [questionID], at: start)
        let secondRun = try secondDevice.begin(lesson, mode: .review, profileID: learner, questionIDs: [questionID], at: start)
        try complete(&firstDevice, runID: firstRun, wrong: [questionID])
        try complete(&secondDevice, runID: secondRun)
        firstDevice.runs.append(contentsOf: secondDevice.runs)
        firstDevice.reconcileReviews()
        XCTAssertEqual(firstDevice.reviews.first?.questionIDs, [questionID])
        let forward = firstDevice.reviews.first?.id
        firstDevice.runs.reverse()
        firstDevice.reconcileReviews()
        XCTAssertEqual(firstDevice.reviews.first?.id, forward)
        XCTAssertEqual(firstDevice.reviews.first?.questionIDs, [questionID])
    }

    func testLessonMistakesRemainSeparateFromAssistedReviewsAndResumeAfterRestore() throws {
        let lesson = GrammarCatalog.lessons[0]
        let other = GrammarCatalog.lessons[1]
        let missed = lesson.questions[0].id
        let assisted = lesson.questions[1].id
        var state = GrammarState()
        let full = try state.begin(lesson, mode: .full, profileID: learner, at: start)
        try complete(&state, runID: full, wrong: [missed], supported: [assisted])
        let otherFull = try state.begin(other, mode: .full, profileID: learner, at: start)
        try complete(&state, runID: otherFull, wrong: [other.questions[0].id])
        let general = try state.begin(lesson, mode: .review, profileID: learner,
                                      questionIDs: [missed, assisted], at: start.addingTimeInterval(10))

        XCTAssertEqual(state.pendingMistakeIDs(for: lesson), [missed])
        let retry = try state.beginMistakeReview(for: lesson, profileID: learner, at: start.addingTimeInterval(20))
        XCTAssertNotEqual(retry, general)
        XCTAssertEqual(state.run(id: retry)?.questionIDs, [missed])
        XCTAssertEqual(state.run(id: retry)?.stage, .questions)
        state = try roundTrip(state)
        XCTAssertEqual(try state.beginMistakeReview(for: lesson, profileID: learner, at: start.addingTimeInterval(21)), retry)
        try complete(&state, runID: retry, supported: [missed], at: start.addingTimeInterval(22))
        XCTAssertEqual(state.pendingMistakeIDs(for: lesson), [missed])

        let secondTry = try state.beginMistakeReview(for: lesson, profileID: learner, at: start.addingTimeInterval(30))
        try complete(&state, runID: secondTry, at: start.addingTimeInterval(31))
        XCTAssertEqual(state.pendingMistakeIDs(for: lesson), [])
        XCTAssertThrowsError(try state.beginMistakeReview(for: lesson, profileID: learner, at: start.addingTimeInterval(40)))
        XCTAssertEqual(state.dueCards(at: start.addingTimeInterval(41)).first { $0.lesson.id == lesson.id }?.questionIDs, [assisted])
        XCTAssertEqual(state.pendingMistakeIDs(for: other), [other.questions[0].id])
        XCTAssertEqual(state.run(id: general)?.stage, .lesson)
        try state.validateForRestore(profileID: learner)
    }

    func testLessonEmphasisMatchesItsSourceAndUnmarkedLessonsKeepTheirActualExamples() throws {
        let original = GrammarCatalog.lessons[0]
        let featured = try XCTUnwrap(GrammarCatalog.featuredExample(for: original))
        XCTAssertEqual(featured.firstFocus?.form, "studies")
        let pack = try ImportedGrammarCatalog.load()
        let agreement = try XCTUnwrap(pack.lessons.first { $0.id == "br-grammar-sv-agreement-core" })
        let example = try XCTUnwrap(GrammarCatalog.featuredExample(for: agreement))
        XCTAssertEqual(example.first, "The depot opens at six.")
        XCTAssertEqual(example.firstFocus?.anchor, "depot")
        let unmarked = try XCTUnwrap(pack.lessons.first { $0.id != agreement.id })
        XCTAssertEqual(GrammarCatalog.featuredExample(for: unmarked), unmarked.examples.first)
    }

    func testBothReviewEntrancesReuseTheSameDraftWhenTheirQuestionsMatch() throws {
        let lesson = GrammarCatalog.lessons[0]
        let missed = lesson.questions[1].id
        var state = GrammarState()
        let original = try state.begin(lesson, mode: .short, profileID: learner, at: start)
        try complete(&state, runID: original, wrong: [missed])
        let general = try state.begin(lesson, mode: .review, profileID: learner,
                                      questionIDs: [missed], at: start.addingTimeInterval(10))
        XCTAssertEqual(try state.beginMistakeReview(for: lesson, profileID: learner, at: start.addingTimeInterval(11)), general)
        XCTAssertEqual(state.run(id: general)?.stage, .questions)
        try complete(&state, runID: general, wrong: [missed], at: start.addingTimeInterval(15))
        let targeted = try state.beginMistakeReview(for: lesson, profileID: learner, at: start.addingTimeInterval(20))
        XCTAssertEqual(try state.begin(lesson, mode: .review, profileID: learner, questionIDs: [missed], at: start.addingTimeInterval(21)), targeted)
        XCTAssertEqual(state.runs.filter { $0.completedAt == nil }.count, 1)
    }

    func testOlderLessonSnapshotCanResumeWithCurrentEditorialMarks() throws {
        let lesson = GrammarCatalog.lessons[0]
        var state = GrammarState()
        let id = try state.begin(lesson, mode: .short, profileID: learner, at: start)
        var encodedRun = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(state.runs[0])) as? [String: Any])
        var encodedLesson = try XCTUnwrap(encodedRun["lesson"] as? [String: Any])
        var examples = try XCTUnwrap(encodedLesson["examples"] as? [[String: Any]])
        for index in examples.indices {
            examples[index].removeValue(forKey: "firstFocus")
            examples[index].removeValue(forKey: "secondFocus")
        }
        encodedLesson["examples"] = examples
        encodedRun["lesson"] = encodedLesson
        let data = try JSONSerialization.data(withJSONObject: ["runs": [encodedRun]])
        var restored = try JSONDecoder().decode(GrammarState.self, from: data)
        try restored.validateForRestore(profileID: learner)
        XCTAssertEqual(try restored.begin(lesson, mode: .short, profileID: learner, at: start), id)
        let saved = try XCTUnwrap(restored.run(id: id))
        XCTAssertNil(saved.reviewScope)
        XCTAssertNil(saved.lesson.examples.first?.firstFocus)
        XCTAssertEqual(GrammarCatalog.featuredExample(for: saved.lesson)?.firstFocus?.form, "studies")
    }

    private func complete(
        _ state: inout GrammarState, runID: UUID, wrong: Set<String> = [], supported: Set<String> = [], at date: Date? = nil
    ) throws {
        let time = date ?? start.addingTimeInterval(1)
        try state.beginExercises(runID: runID)
        let run = try XCTUnwrap(state.run(id: runID))
        for question in run.questions {
            if supported.contains(question.id) { try state.useSupport(questionID: question.id, runID: runID, explanation: false) }
            let choice: String
            if wrong.contains(question.id) {
                choice = try XCTUnwrap(question.options.first { $0.id != question.correctOptionID }).id
            } else { choice = question.correctOptionID }
            try state.select(choice, questionID: question.id, runID: runID)
            try state.submitAnswer(questionID: question.id, runID: runID, at: time)
            try state.advance(questionID: question.id, runID: runID)
        }
        try state.finish(runID: runID, at: time.addingTimeInterval(1))
    }

    private func roundTrip(_ state: GrammarState) throws -> GrammarState {
        try JSONDecoder().decode(GrammarState.self, from: JSONEncoder().encode(state))
    }
}
