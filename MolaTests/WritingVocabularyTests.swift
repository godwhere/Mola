import Foundation
import ImageIO
import Testing
@testable import Mola

@MainActor
struct WritingVocabularyTests {
    @Test func everyWritingTaskHasItsOwnCompleteAttributedModel() throws {
        let tasks = WritingCatalog.tasks
        #expect(tasks.filter(\.isTask1).count == 44)
        #expect(tasks.filter { !$0.isTask1 }.count == 58)
        var bodies = Set<[String]>()
        var sourceCounts: [String: Int] = [:]
        for task in tasks {
            let model = try #require(WritingModelEssayCatalog.essay(for: task))
            #expect(model.version == task.version && model.context == task.context)
            #expect(model.paragraphs.count >= 3)
            #expect(model.paragraphs.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            #expect(model.wordCount >= task.minimumWords)
            #expect(model.paragraphs.joined(separator: "\n\n") != task.exampleParagraph)
            #expect(model.source == (task.id.hasPrefix("br-") ? "BandReady · CC0 1.0" : "雅思魔啦原创范文"))
            bodies.insert(model.paragraphs)
            sourceCounts[model.source, default: 0] += 1
        }
        #expect(bodies.count == tasks.count)
        #expect(sourceCounts == ["BandReady · CC0 1.0": 80, "雅思魔啦原创范文": 22])
    }

    @Test func writingModelPreservesArchivedPromptsAndFigures() throws {
        let chartTask = WritingCatalog.tasks.first { $0.isTask1 }
        let current = try #require(chartTask)
        let encoded = try JSONEncoder().encode(current)
        let snapshot = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let priorValues: [(String, Any)] = [("version", current.version + 1), ("situation", "An earlier prompt."),
                                            ("instruction", "Compare the original figures.")]
        for (field, value) in priorValues {
            var changed = snapshot
            changed[field] = value
            let prior = try JSONDecoder().decode(WritingTask.self, from: JSONSerialization.data(withJSONObject: changed))
            #expect(WritingModelEssayCatalog.essay(for: prior) == nil)
            #expect(prior.exampleParagraph == current.exampleParagraph)
        }
        var differentFigure = current
        differentFigure.context = LearningQuestionContext(text: "Figures from a previous edition.", imageName: current.context?.imageName)
        #expect(WritingModelEssayCatalog.essay(for: differentFigure) == nil)
    }

    @Test func writingModelsStayHiddenForAnActiveTimedTaskAcrossRelaunchAndReappearAfterSubmission() throws {
        let fixture = try FragmentTestStore()
        defer { fixture.remove() }
        let task = try #require(WritingCatalog.tasks.first)
        let otherTask = try #require(WritingCatalog.tasks.last)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(WritingModelEssayCatalog.essay(for: task, in: fixture.store.state.writing) != nil)
        let id = try WritingUseCases.open(task, in: fixture.store, at: start)
        let reopened = try fixture.reopen()
        #expect(WritingModelEssayCatalog.essay(for: task, in: reopened.state.writing) == nil)
        #expect(WritingModelEssayCatalog.essay(for: otherTask, in: reopened.state.writing) != nil)
        let end = start.addingTimeInterval(30)
        _ = try WritingUseCases.submit(id: id, in: reopened, at: end,
                                       latestInput: WritingInput(essay: "My own response."), editedAt: end)
        #expect(WritingModelEssayCatalog.essay(for: task, in: reopened.state.writing) != nil)
        _ = try WritingUseCases.open(task, revising: id, in: reopened, at: end)
        #expect(WritingModelEssayCatalog.essay(for: task, in: reopened.state.writing) != nil)
        _ = try WritingUseCases.open(task, in: reopened, at: end)
        #expect(WritingModelEssayCatalog.essay(for: task, in: reopened.state.writing) == nil)
    }

    @Test func academicTaskOneFiguresAndTwentyMinuteDeadlineSurviveRestore() throws {
        let imported = try ImportedLearningCatalog.load().writing.filter(\.isTask1)
        #expect(imported.count == 44)
        for task in imported {
            #expect(task.isValid && task.timeLimit == 1_200 && task.minimumWords == 150)
            let context = try #require(task.context)
            let url = try #require(context.rasterImageURL())
            let image = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            #expect(CGImageSourceCreateImageAtIndex(image, 0, nil) != nil)
            let restored = try JSONDecoder().decode(WritingTask.self, from: JSONEncoder().encode(task))
            #expect(restored == task)
        }
        let fixture = try FragmentTestStore()
        defer { fixture.remove() }
        let task = try #require(imported.first)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let deadline = start.addingTimeInterval(1_200)
        let id = try WritingUseCases.open(task, in: fixture.store, at: start)
        #expect(fixture.store.state.writing.activeTest?.deadline == deadline)
        let timely = WritingInput(essay: "Overall, the leading category was clearly larger than the remaining categories.")
        try WritingUseCases.save(timely, id: id, editedAt: deadline.addingTimeInterval(-1), in: fixture.store)
        let reopened = try fixture.reopen()
        let result = try WritingUseCases.submit(id: id, in: reopened, at: deadline.addingTimeInterval(2),
            latestInput: WritingInput(essay: "This late text must not replace the saved report."),
            editedAt: deadline.addingTimeInterval(1))
        #expect(result.finish == .expired && result.elapsed == 1_200 && result.input == timely)
        #expect(result.task.context == task.context && result.task.minimumWords == 150)
        try reopened.state.validateForRestore()
        let taskTwo = try #require(WritingCatalog.tasks.first { !$0.isTask1 })
        #expect(taskTwo.timeLimit == 2_400 && taskTwo.minimumWords == 250)
    }

    @Test func writingKeepsDraftAndFreezesFirstSubmissionAndRevision() throws {
        let fixture = try FragmentTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        let task = try #require(WritingCatalog.tasks.first)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let edited = start.addingTimeInterval(60)
        let initial = WritingInput(outline: "First reason", essay: "Public libraries give everyone a quiet place to study.")
        let id = try WritingUseCases.open(task, in: store, at: start)
        try WritingUseCases.save(initial, id: id, editedAt: edited, in: store)

        let reopened = try fixture.reopen()
        #expect(reopened.state.writing.activeTest?.input == initial)
        #expect(reopened.state.writing.activeTest?.deadline == start.addingTimeInterval(2_400))
        let attempt = try WritingUseCases.submit(id: id, in: reopened, at: edited)
        let repeatSubmit = try WritingUseCases.submit(
            id: id, in: reopened, at: edited,
            latestInput: WritingInput(essay: "A later submission."), editedAt: edited
        )
        #expect(attempt.input == repeatSubmit.input)
        #expect(reopened.state.activity.filter { $0.id == id }.count == 1)
        let review = WritingSelfReview(ratings: [.response: .priority], nextChange: "Explain the trade-off.")
        try WritingUseCases.saveReview(review, id: id, in: reopened)

        let revisionID = try WritingUseCases.open(task, revising: id, in: reopened, at: edited.addingTimeInterval(1))
        let revisionText = WritingInput(essay: initial.essay + " Some neighbourhoods have limited alternatives.")
        let revisionDate = edited.addingTimeInterval(5)
        let revision = try WritingUseCases.submit(
            id: revisionID, in: reopened, at: revisionDate, latestInput: revisionText, editedAt: revisionDate
        )

        #expect(revision.previousID == id)
        #expect(revision.input == revisionText)
        #expect(reopened.state.writing.attempts.first?.input == initial)
        #expect(reopened.state.writing.reviews[id] == review)
        #expect(reopened.state.activity.map(\.scope) == [.test, .review])
        try reopened.state.validateForRestore()
    }

    @Test func writingExpiryUsesOnlyTextEnteredWithinTimeLimit() throws {
        let fixture = try FragmentTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        let task = try #require(WritingCatalog.tasks.first)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let id = try WritingUseCases.open(task, in: store, at: start)
        let deadline = start.addingTimeInterval(2_400)
        let timely = WritingInput(essay: "Some residents need a quiet place to work.")
        try WritingUseCases.save(timely, id: id, editedAt: deadline.addingTimeInterval(-1), in: store)
        let late = WritingInput(essay: "This was typed after time was up.")

        let outcome = try WritingUseCases.submit(
            id: id, in: store, at: deadline.addingTimeInterval(2),
            latestInput: late, editedAt: deadline.addingTimeInterval(1)
        )

        #expect(outcome.finish == .expired)
        #expect(outcome.input == timely)
        #expect(outcome.elapsed == 2_400)
        #expect(outcome.submittedAt == deadline)
        #expect(store.state.writing.activeTest == nil)
        #expect(WritingInput.wordCount("A well-known author’s example is high-quality. 123.") == 7)
    }

    @Test func vocabularyResumesRecallAndQueuesMissedWordWithItsSource() throws {
        let fixture = try FragmentTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        let group = try #require(VocabularyCatalog.groups.first)
        let id = try VocabularyUseCases.open(group, in: store)
        for _ in group.entries { try VocabularyUseCases.advance(runID: id, in: store) }
        let wrong = group.entries[1]
        try VocabularyUseCases.select(wrong.id, runID: id, in: store)
        let reopened = try fixture.reopen()

        #expect(reopened.state.vocabulary.activeRun?.selectionID == wrong.id)
        try VocabularyUseCases.check(runID: id, in: reopened)
        try VocabularyUseCases.advance(runID: id, in: reopened)
        for entry in group.entries.dropFirst() {
            try VocabularyUseCases.select(entry.id, runID: id, in: reopened)
            try VocabularyUseCases.check(runID: id, in: reopened)
            try VocabularyUseCases.advance(runID: id, in: reopened)
        }
        try VocabularyUseCases.advance(runID: id, in: reopened)

        #expect(reopened.state.vocabulary.runs.first?.correct == group.entries.count - 1)
        #expect(reopened.state.activity.count == 1)
        #expect(reopened.state.activity.first?.scope == .learning)
        #expect(reopened.state.learning.expressions.first?.sourceActivityID == id)
        #expect(reopened.state.learning.reviewCards.first?.originalAttemptID == id)
        try reopened.state.validateForRestore()
    }

    @Test func oldSnapshotDoesNotTurnPracticeIntoATest() throws {
        var state = StudyState()
        state.activity = [
            StudyActivity(kind: .lesson, title: "微课", detail: "完成"),
            StudyActivity(kind: .listening, title: "旧听力", detail: "学习模式")
        ]
        let encoded = try JSONEncoder().encode(state)
        var legacy = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        for key in ["reading", "writing", "vocabulary"] { legacy.removeValue(forKey: key) }
        let old = try JSONSerialization.data(withJSONObject: legacy)

        let upgraded = try JSONDecoder().decode(StudyState.self, from: old)

        #expect(upgraded.profile.id == state.profile.id)
        #expect(upgraded.activity.map(\.scope) == [.learning, .practice])
        #expect(upgraded.vocabulary.runs.isEmpty)
        #expect(upgraded.writing.attempts.isEmpty)
        #expect(upgraded.reading.activeRun == nil)
    }
}

@MainActor
private struct FragmentTestStore {
    private let root: URL
    private let files: StudyMediaFiles
    let store: StudyStore

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "MolaAB-\(UUID())")
        files = try StudyMediaFiles(root: root, cacheDirectory: root.appending(path: "Cache"))
        store = try StudyStore(repository: SwiftDataStudyRepository(url: root.appending(path: "Personal.store")), files: files)
    }

    func reopen() throws -> StudyStore {
        try StudyStore(repository: SwiftDataStudyRepository(url: root.appending(path: "Personal.store")), files: files)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}
