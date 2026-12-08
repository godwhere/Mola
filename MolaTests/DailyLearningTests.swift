import Foundation
import Testing
@testable import Mola

@MainActor
struct DailyLearningTests {
    @Test func previewKeepsItsRecommendationsAndCountsAnArticleFinishedElsewhere() throws {
        let fixture = try DailyFixture()
        defer { fixture.remove() }
        let store = fixture.store
        let now = fixture.today
        try DailyLearningUseCases.prepare(in: store, at: now)
        let initial = DailyLearningUseCases.plan(in: store.state, at: now)
        #expect(initial.completedCount == 0 && initial.target == 2)
        #expect(initial.words.newCount == 5)
        #expect(initial.primary == .vocabulary)
        #expect(initial.reading?.article.difficulty == .a2)
        #expect(initial.listening?.lesson.skill == .correction)
        #expect(store.state.vocabulary.sessions.isEmpty && store.state.learning.lessonRuns.isEmpty && store.state.articles.progress.isEmpty)

        let article = ArticleCatalog.twentyMinutes
        try ArticleUseCases.open(article, in: store, date: now)
        let revise = try #require(ArticleVocabularyLookup.entries(for: "revise").first { $0.id == "revise" })
        try FavoriteUseCases.save([.word(revise, at: now)], in: store)
        #expect(DailyLearningUseCases.plan(in: store.state, at: now).completedCount == 0)
        #expect(store.state.vocabulary.memory(entryID: revise.id) == nil)
        #expect(try VocabularyUseCases.queue(entryID: revise.id, in: store, at: now))
        #expect(try !VocabularyUseCases.queue(entryID: revise.id, in: store, at: now))
        let group = try #require(try VocabularyUseCases.openDaily(in: store, at: now))
        #expect(store.state.vocabulary.activeSession?.cards.first?.entry.id == revise.id)
        try ArticleUseCases.completeReading(article, in: store, date: now)
        try ArticleUseCases.completeReading(article, in: store, date: now)

        let reopened = try fixture.reopen()
        let plan = DailyLearningUseCases.plan(in: reopened.state, at: now)
        #expect(plan.selection == initial.selection)
        #expect(plan.reading?.article.id == article.id)
        #expect(plan.completedCount == 1 && !plan.isComplete)
        #expect(plan.words.active?.id == group)
        #expect(reopened.state.activity.filter { $0.kind == .articleReading }.count == 1)
        let tomorrow = DailyLearningUseCases.plan(in: reopened.state, at: now.addingTimeInterval(86_400))
        #expect(tomorrow.selection.preferredAlternative == .listening)
    }

    @Test func twentyDueCardsProduceFiveReviewsAndResumeTheThirdCard() throws {
        let fixture = try DailyFixture()
        defer { fixture.remove() }
        let store = fixture.store
        let earlier = fixture.today.addingTimeInterval(-86_400)
        for _ in 0..<4 {
            let session = try #require(try VocabularyUseCases.openDaily(in: store, at: earlier, allowExtraNew: true))
            for _ in 0..<5 { try rateCurrentCard(session, in: store, at: earlier) }
        }
        #expect(store.state.vocabulary.dueMemories(at: fixture.today).count == 20)
        let plan = DailyLearningUseCases.plan(in: store.state, at: fixture.today)
        #expect(plan.words.reviewCount == 5 && plan.words.newCount == 0)
        let session = try #require(try VocabularyUseCases.openDaily(in: store, at: fixture.today))
        try rateCurrentCard(session, in: store, at: fixture.today)
        try rateCurrentCard(session, in: store, at: fixture.today)
        let third = try #require(store.state.vocabulary.activeSession?.currentCard)
        try VocabularyUseCases.revealDaily(sessionID: session, cardID: third.id, usingHint: true, in: store)

        let reopened = try fixture.reopen()
        #expect(try VocabularyUseCases.openDaily(in: reopened, at: fixture.today) == session)
        #expect(reopened.state.vocabulary.activeSession?.cursor == 2)
        #expect(reopened.state.vocabulary.activeSession?.currentCard?.id == third.id)
        #expect(reopened.state.vocabulary.activeSession?.currentCard?.phase == .feedback)
        let boundary = DailyLearningUseCases.day(for: reopened.state.profile, at: fixture.today).end
        for _ in 0..<3 { try rateCurrentCard(session, in: reopened, at: boundary) }
        #expect(DailyLearningUseCases.plan(in: reopened.state, at: fixture.today).words.completed == nil)
        #expect(DailyLearningUseCases.plan(in: reopened.state, at: boundary).words.completed?.id == session)
        try reopened.state.validateForRestore()
    }

    @Test func regularWordGroupRespectsTheLimitAndOldCompletionsDoNotFillMissedDays() throws {
        let fixture = try DailyFixture()
        defer { fixture.remove() }
        let store = fixture.store
        let now = fixture.today
        try store.update { $0.vocabulary.settings.dailyNewLimit = 1 }
        let first = try #require(try VocabularyUseCases.openDaily(in: store, at: now))
        #expect(store.state.vocabulary.activeSession?.mode == .daily)
        #expect(store.state.vocabulary.activeSession?.cards.count == 1)
        try rateCurrentCard(first, in: store, at: now)
        #expect(try VocabularyUseCases.openDaily(in: store, at: now) == nil)
        let plan = DailyLearningUseCases.plan(in: store.state, at: now)
        #expect(plan.completedCount == 1 && plan.target == 2)

        let followingDay = now.addingTimeInterval(2 * 86_400)
        let empty = try DailyFixture()
        defer { empty.remove() }
        try empty.store.update { $0.vocabulary.settings.dailyNewLimit = 0 }
        let fallback = DailyLearningUseCases.plan(in: empty.store.state, at: followingDay)
        #expect(fallback.target == 1 && fallback.primary == .reading)
        #expect(DailyLearningUseCases.plan(in: store.state, at: followingDay).completedCount == 0)
        try ArticleUseCases.completeReading(ArticleCatalog.sharedTable, in: empty.store, date: followingDay)
        #expect(DailyLearningUseCases.plan(in: empty.store.state, at: followingDay).isComplete)
    }

    @Test func listeningKeepsTheFirstAnswerAcrossMidnightAndSharesTheReadingPoint() throws {
        let fixture = try DailyFixture()
        defer { fixture.remove() }
        let store = fixture.store
        let midnight = DailyLearningUseCases.day(for: store.state.profile, at: fixture.today).end
        let started = midnight.addingTimeInterval(-90)
        let runID = UUID()
        try store.update { state in
            _ = state.learning.startLesson(id: runID, at: started)
            try state.learning.advanceLesson(runID: runID, profileID: state.profile.id, timeZoneID: fixture.zone, at: started)
            try state.learning.applyLessonSupport(.play, runID: runID, at: started)
            let question = try #require(state.learning.lessonRun(id: runID)?.stageQuestions.first)
            try state.learning.saveLessonDraft(correctAnswer(question), questionID: question.id, runID: runID)
            try state.learning.submitLessonQuestion(questionID: question.id, runID: runID, profileID: state.profile.id, at: started)
        }
        let original = try #require(store.state.learning.attempts.first)
        let reopened = try fixture.reopen()
        let startingPlan = DailyLearningUseCases.plan(in: reopened.state, at: midnight)
        #expect(startingPlan.completedCount == 0 && startingPlan.primary == .listening)
        #expect(startingPlan.listening?.active?.stage == .firstAttempt)

        try reopened.update { state in
            try finishLesson(runID, in: &state, at: midnight, zone: fixture.zone)
            try state.learning.advanceLesson(runID: runID, profileID: state.profile.id, timeZoneID: fixture.zone, at: midnight)
        }
        #expect(reopened.state.learning.attempts.first == original)
        #expect(reopened.state.learning.completions.count == 1)
        #expect(reopened.state.learning.completions.first?.dayKey == LearningState.dayKey(for: midnight, timeZoneID: fixture.zone))
        #expect(DailyLearningUseCases.plan(in: reopened.state, at: started).completedListening == nil)
        #expect(DailyLearningUseCases.plan(in: reopened.state, at: midnight).completedListening?.id == runID)
        try ArticleUseCases.completeReading(ArticleCatalog.sharedTable, in: reopened, date: midnight)
        #expect(DailyLearningUseCases.plan(in: reopened.state, at: midnight).completedCount == 1)
    }

    @Test func exhaustedCatalogsOfferRereadsAndWeakSkillsWithIndependentHistory() throws {
        let fixture = try DailyFixture()
        defer { fixture.remove() }
        let store = fixture.store
        let earlier = fixture.today.addingTimeInterval(-172_800)
        let article = ArticleCatalog.sharedTable
        let question = try #require(article.questions.first)
        try ArticleUseCases.answer(questionID: question.id, option: question.correctIndex, article: article, in: store, date: earlier)
        for (offset, article) in ArticleCatalog.articles.enumerated() {
            try ArticleUseCases.completeReading(article, in: store, date: earlier.addingTimeInterval(Double(offset)))
        }
        try store.update { state in
            for (offset, lesson) in LearningCatalog.lessons.enumerated() {
                let date = earlier.addingTimeInterval(Double(offset))
                let id = state.learning.startLesson(lesson, at: date)
                try finishLesson(id, in: &state, at: date, zone: fixture.zone, useHint: lesson.skill == .time || lesson.skill == .plural)
            }
        }

        let plan = DailyLearningUseCases.plan(in: store.state, at: fixture.today)
        #expect(plan.reading?.article.id == article.id && plan.reading?.isReread == true)
        #expect(plan.listening?.lesson.skill == .time && plan.listening?.isRepeat == true)
        let rereadID = try ArticleUseCases.startReread(article, in: store, date: fixture.today)
        #expect(try ArticleUseCases.startReread(article, in: store, date: fixture.today) == rereadID)
        try ArticleUseCases.move(to: 1, article: article, rereadID: rereadID, in: store, date: fixture.today)
        let reopened = try fixture.reopen()
        #expect(DailyLearningUseCases.plan(in: reopened.state, at: fixture.today).reading?.progress?.paragraphIndex == 1)
        let different = (question.correctIndex + 1) % question.options.count
        try ArticleUseCases.answer(questionID: question.id, option: different, article: article,
                                   rereadID: rereadID, in: reopened, date: fixture.today)
        try ArticleUseCases.completeReading(article, rereadID: rereadID, in: reopened, date: fixture.today)
        try ArticleUseCases.completeReading(article, rereadID: rereadID, in: reopened, date: fixture.today)
        #expect(reopened.state.articles.progress(for: article)?.answers[question.id] == question.correctIndex)
        #expect(reopened.state.articles.progress(for: article)?.completedAt == earlier)
        #expect(reopened.state.articles.progress(for: article, rereadID: rereadID)?.answers[question.id] == different)
        #expect(reopened.state.activity.filter { $0.id == rereadID }.count == 1)
        let sync = try ManagedStudyProjection.capture(reopened.state, accountID: reopened.state.profile.id, selection: .init())
        let rereadKey = ManagedRecordKey(type: "lessonRun", id: rereadID)
        #expect(sync[rereadKey]?.payload["recordKind"]?.text == "articlesRereads")

        let lesson = try #require(plan.listening?.lesson)
        let first = try #require(reopened.state.learning.completions.first { $0.lessonID == lesson.id })
        let originalAnswers = reopened.state.learning.attempts.filter { $0.runID == first.id }
        let repeatID = UUID()
        try reopened.update { state in
            _ = state.learning.startLesson(lesson, id: repeatID, at: fixture.today, repeatCompleted: true)
            try finishLesson(repeatID, in: &state, at: fixture.today, zone: fixture.zone)
        }
        #expect(reopened.state.learning.attempts.filter { $0.runID == first.id } == originalAnswers)
        #expect(reopened.state.learning.attempts.contains { $0.runID == repeatID })
        #expect(reopened.state.learning.rewards.filter { $0.lessonID == lesson.id }.map(\.completionID) == [first.id])
        #expect(DailyLearningUseCases.plan(in: reopened.state, at: fixture.today).completedCount == 1)
        try DailyLearningUseCases.changeReadingDifficulty(.b1, in: reopened, at: fixture.today)
        #expect(DailyLearningUseCases.plan(in: reopened.state, at: fixture.today).reading?.article.difficulty == .b1)
        try reopened.state.validateForRestore()
    }

    private func rateCurrentCard(_ session: UUID, in store: StudyStore, at date: Date) throws {
        let card = try #require(store.state.vocabulary.activeSession?.currentCard)
        if card.phase == .study { try VocabularyUseCases.startRecall(sessionID: session, cardID: card.id, in: store) }
        if card.phase != .feedback {
            try VocabularyUseCases.revealDaily(sessionID: session, cardID: card.id, usingHint: true, in: store)
        }
        try VocabularyUseCases.rateDaily(.forgot, sessionID: session, cardID: card.id, in: store, at: date)
    }

    private func finishLesson(_ id: UUID, in state: inout StudyState, at date: Date, zone: String, useHint: Bool = false) throws {
        let profileID = state.profile.id
        for _ in LessonStage.allCases {
            let run = try #require(state.learning.lessonRun(id: id))
            if run.stage == .finish { return }
            if run.stage == .firstAttempt || run.stage == .transfer, run.assistance[run.step]?.playCount ?? 0 == 0 {
                try state.learning.applyLessonSupport(.play, runID: id, at: date)
            }
            if useHint && run.stage == .firstAttempt && !run.strictPlayback {
                try state.learning.applyLessonSupport(.hint, runID: id, at: date)
            }
            for question in run.stageQuestions where run.attemptIDs[question.id] == nil {
                try state.learning.saveLessonDraft(correctAnswer(question), questionID: question.id, runID: id)
                if run.skill != .mixed {
                    try state.learning.submitLessonQuestion(questionID: question.id, runID: id, profileID: profileID, at: date)
                }
            }
            if run.skill == .mixed && run.stage == .firstAttempt {
                _ = try state.learning.submitCombinedLesson(runID: id, profileID: profileID, timeZoneID: zone, at: date)
            } else {
                try state.learning.advanceLesson(runID: id, profileID: profileID, timeZoneID: zone, at: date)
            }
        }
        #expect(state.learning.lessonRun(id: id)?.completedAt != nil)
    }

    private func correctAnswer(_ question: LearningQuestion) -> LearningAnswer {
        switch question.rule {
        case let .choice(id): .choice(id)
        case let .multiple(ids, _): .multiple(ids)
        case let .text(accepted, _, _): .text(accepted[0])
        }
    }
}

@MainActor
private struct DailyFixture {
    let zone = "Asia/Shanghai"
    let today = Date(timeIntervalSince1970: 1_797_000_000)
    let root: URL
    let files: StudyMediaFiles
    let store: StudyStore

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "MolaDaily-\(UUID())")
        files = try StudyMediaFiles(root: root, cacheDirectory: root.appending(path: "Cache"))
        store = try StudyStore(repository: SwiftDataStudyRepository(url: root.appending(path: "Personal.store")), files: files)
        try store.update {
            var schedule = StudySchedule()
            schedule.timeZoneID = zone
            $0.profile.changeSchedule(to: schedule, at: today.addingTimeInterval(-3 * 86_400))
        }
    }

    func reopen() throws -> StudyStore {
        try StudyStore(repository: SwiftDataStudyRepository(url: root.appending(path: "Personal.store")), files: files)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}
