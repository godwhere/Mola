import Foundation
import XCTest
@testable import Mola

final class ImportedGrammarTests: XCTestCase {
    func testPackHasSixtyCompleteChineseLessonsAcrossAllExistingCategories() throws {
        let pack = try ImportedGrammarCatalog.load()
        XCTAssertTrue(pack.isValid)
        XCTAssertEqual(pack.lessons.count, 60)
        XCTAssertEqual(Set(pack.lessons.map(\.category)), Set(GrammarCategory.allCases))
        XCTAssertEqual(Set(pack.lessons.flatMap(\.questions).map(\.id)).count, 300)
        for lesson in pack.lessons {
            XCTAssertEqual(GrammarCatalog.lesson(id: lesson.id), lesson)
            XCTAssertTrue(lesson.source.contains("BandReady") && lesson.source.contains("CC0-1.0"))
            XCTAssertTrue(hasChinese(lesson.title) && hasChinese(lesson.rule) && hasChinese(lesson.summary), lesson.id)
            XCTAssertTrue(hasChinese(lesson.transferTranslation), lesson.id)
            XCTAssertEqual(lesson.examples.count, 2)
            for pair in lesson.examples {
                XCTAssertFalse(pair.first.isEmpty || pair.second.isEmpty)
                XCTAssertTrue(hasChinese(pair.firstTranslation) && hasChinese(pair.secondTranslation))
                XCTAssertFalse(pair.firstTranslation.contains("⟦ZH:") || pair.secondTranslation.contains("⟦ZH:"))
            }
            for question in lesson.questions {
                XCTAssertTrue(hasChinese(question.prompt) && hasChinese(question.explanation) && hasChinese(question.hint))
                XCTAssertFalse(question.prompt.contains("⟦ZH:") || question.explanation.contains("⟦ZH:"))
                XCTAssertEqual(Set(question.options.map(\.text)).count, question.options.count)
                XCTAssertFalse(question.correctAnswer.isEmpty)
            }
        }
        XCTAssertNil(ImportedGrammarCatalog.source(for: "sentence-agreement"))
        XCTAssertTrue(GrammarCatalog.matching(search: "条件句", difficulty: nil).contains { $0.id == "br-grammar-cond-third" })
    }

    func testEveryImportedFullLessonCanCompleteAndRestoreItsFiveAnswers() throws {
        let pack = try ImportedGrammarCatalog.load()
        let owner = UUID()
        let started = Date(timeIntervalSince1970: 1_800_000_000)
        for lesson in pack.lessons {
            var state = GrammarState()
            let runID = try state.begin(lesson, mode: .full, profileID: owner, at: started)
            try state.beginExercises(runID: runID)
            for question in lesson.questions {
                try state.select(question.correctOptionID, questionID: question.id, runID: runID)
                try state.submitAnswer(questionID: question.id, runID: runID, at: started.addingTimeInterval(1))
                try state.advance(questionID: question.id, runID: runID)
            }
            try state.saveTransfer("I can use this structure in my own writing.", runID: runID)
            try state.showTransferReference(runID: runID)
            let finished = try state.finish(runID: runID, at: started.addingTimeInterval(10))
            XCTAssertEqual(finished.correctCount, 5)
            XCTAssertEqual(finished.independentCorrectCount, 5)
            XCTAssertTrue(finished.isValid)
            let restored = try JSONDecoder().decode(GrammarState.self, from: JSONEncoder().encode(state))
            try restored.validateForRestore(profileID: owner)
            XCTAssertEqual(restored.run(id: runID)?.lesson, lesson)
            XCTAssertEqual(restored.run(id: runID)?.responses.count, 5)
            XCTAssertEqual(restored.run(id: runID)?.transferText, "I can use this structure in my own writing.")
            XCTAssertTrue(restored.dueCards(at: started.addingTimeInterval(20)).isEmpty)
        }
    }

    func testImportedShortAndFullRunsShareReviewWithoutExpandingShortSession() throws {
        let lesson = try XCTUnwrap(ImportedGrammarCatalog.load().lessons.first)
        let owner = UUID()
        let started = Date(timeIntervalSince1970: 1_800_000_000)
        var state = GrammarState()
        let shortID = try state.begin(lesson, mode: .short, profileID: owner, at: started)
        let fullID = try state.begin(lesson, mode: .full, profileID: owner, at: started)
        XCTAssertEqual(state.run(id: shortID)?.questionIDs.count, 2)
        XCTAssertEqual(state.run(id: fullID)?.questionIDs.count, 5)
        try state.beginExercises(runID: shortID)
        for question in lesson.questions.prefix(2) {
            try state.select(question.correctOptionID, questionID: question.id, runID: shortID)
            if question.id == lesson.questions[0].id {
                try state.useSupport(questionID: question.id, runID: shortID, explanation: false)
            }
            try state.submitAnswer(questionID: question.id, runID: shortID, at: started.addingTimeInterval(1))
            try state.advance(questionID: question.id, runID: shortID)
        }
        try state.finish(runID: shortID, at: started.addingTimeInterval(2))
        XCTAssertEqual(state.run(id: shortID)?.independentCorrectCount, 1)
        XCTAssertEqual(state.dueCards(at: started.addingTimeInterval(3)).first?.questionIDs, [lesson.questions[0].id])
        XCTAssertEqual(state.run(id: fullID)?.responses.count, 0)
        try state.validateForRestore(profileID: owner)
    }

    private func hasChinese(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
    }
}
