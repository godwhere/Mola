import Foundation

enum DailyPractice: String, Codable, CaseIterable, Identifiable, Sendable {
    case vocabulary, reading, listening

    var id: Self { self }
}

struct DailyLearningState: Codable, Sendable {
    var readingDifficulty: ArticleDifficulty?
    var selection: DailyLearningSelection?
}

struct DailyLearningSelection: Codable, Equatable, Sendable {
    let dayStart: Date
    let includesVocabulary: Bool
    let preferredAlternative: DailyPractice
    var articleKey: String?
    var lessonID: String?
}

struct DailyLearningPlan {
    struct WordGroup {
        let id: UUID
        let cardCount: Int
        let cardIndex: Int
        let date: Date
    }

    struct Words {
        let active: WordGroup?
        let completed: WordGroup?
        let reviewCount: Int
        let newCount: Int

        var canPractice: Bool { active != nil || reviewCount + newCount > 0 }
    }

    struct Reading {
        let article: ArticleContent
        let progress: ArticleProgress?
        let isReread: Bool

        var rereadID: UUID? { isReread ? progress?.id : nil }
    }

    struct Listening {
        let lesson: ListeningLesson
        let active: LessonRun?
        let completion: LessonCompletion?
        let isRepeat: Bool
    }

    let selection: DailyLearningSelection
    let words: Words
    let reading: Reading?
    let completedReading: ArticleProgress?
    let listening: Listening?
    let completedListening: LessonCompletion?
    let primary: DailyPractice?

    var target: Int { selection.includesVocabulary || words.completed != nil ? 2 : 1 }
    var completedCount: Int {
        (words.completed == nil ? 0 : 1) + (completedReading == nil && completedListening == nil ? 0 : 1)
    }
    var isComplete: Bool { completedCount == target }
}

@MainActor
enum DailyLearningUseCases {
    static func day(for profile: StudyProfile, at now: Date) -> DateInterval {
        let calendar = profile.schedule(at: now).calendar
        guard let day = calendar.dateInterval(of: .day, for: now) else { return DateInterval(start: now, end: now) }
        // A newly effective time zone can begin partway through its local day.
        if let change = profile.pendingSchedule, change.effectiveAt <= now, change.effectiveAt > day.start {
            return DateInterval(start: change.effectiveAt, end: day.end)
        }
        return day
    }

    static func prepare(in store: StudyStore, at now: Date) throws {
        let day = day(for: store.state.profile, at: now)
        guard store.state.daily.selection?.dayStart != day.start else { return }
        let selection = plan(in: store.state, at: now).selection
        try store.update { $0.daily.selection = selection }
    }

    static func changeReadingDifficulty(_ difficulty: ArticleDifficulty, in store: StudyStore, at now: Date) throws {
        guard store.state.daily.readingDifficulty != difficulty else { return }
        var state = store.state
        state.daily.readingDifficulty = difficulty
        state.daily.selection?.articleKey = nil
        state.daily.selection = plan(in: state, at: now).selection
        try store.update { $0.daily = state.daily }
    }

    static func plan(in state: StudyState, at now: Date) -> DailyLearningPlan {
        let day = day(for: state.profile, at: now)
        let words = wordPlan(in: state, day: day, at: now)
        let readings = state.articles.progress + state.articles.rereads
        let lessons = state.learning.completions.filter { LearningCatalog.lesson(id: $0.lessonID) != nil }
        let completedReading = readings.filter { didFinish($0.completedAt, during: day) }
            .max { ($0.completedAt ?? .distantPast, $0.id.uuidString) < ($1.completedAt ?? .distantPast, $1.id.uuidString) }
        let completedListening = lessons.filter { didFinish($0.date, during: day) }
            .max { ($0.date, $0.id.uuidString) < ($1.date, $1.id.uuidString) }
        let difficulty = state.daily.readingDifficulty ?? .a2
        let activeReading = readings.filter {
            $0.completedAt == nil && (state.daily.readingDifficulty == nil || $0.article.difficulty == difficulty)
        }.max { ($0.updatedAt, $0.id.uuidString) < ($1.updatedAt, $1.id.uuidString) }
        let activeListening = state.learning.latestUnfinishedLesson

        let saved = state.daily.selection
        let selectionForToday = saved?.dayStart == day.start ? saved : nil
        var selection = selectionForToday ?? DailyLearningSelection(
            dayStart: day.start,
            includesVocabulary: words.canPractice || words.completed != nil,
            preferredAlternative: nextAlternative(readings: readings, lessons: lessons, before: day.start)
        )

        let suggestedArticle = selection.articleKey.flatMap { key in
            ArticleCatalog.articles.first { $0.key == key } ?? readings.first { $0.article.key == key }?.article
        } ?? activeReading?.article ?? nextArticle(at: difficulty, in: readings)
        let suggestedLesson = selection.lessonID.flatMap(LearningCatalog.lesson(id:))
            ?? activeListening.flatMap { LearningCatalog.lesson(id: $0.catalogID) }
            ?? nextLesson(completions: lessons, attempts: state.learning.attempts)
        selection.articleKey = suggestedArticle?.key
        selection.lessonID = suggestedLesson?.id

        let visibleReading = activeReading ?? completedReading.flatMap {
            state.daily.readingDifficulty == nil || $0.article.difficulty == difficulty ? $0 : nil
        }
        let reading = (visibleReading?.article ?? suggestedArticle).map { article in
            let isReread = visibleReading.map { record in
                state.articles.rereads.contains { $0.id == record.id }
            } ?? (state.articles.progress(for: article)?.completedAt != nil)
            return DailyLearningPlan.Reading(article: article, progress: visibleReading, isReread: isReread)
        }
        let displayedLessonID = activeListening?.catalogID ?? completedListening?.lessonID
        let listening = (displayedLessonID.flatMap(LearningCatalog.lesson(id:)) ?? suggestedLesson).map { lesson in
            let completion = activeListening == nil ? completedListening : nil
            let isRepeat = lessons.contains {
                guard $0.lessonID == lesson.id else { return false }
                guard let completion else { return true }
                return ($0.date, $0.id.uuidString) < (completion.date, completion.id.uuidString)
            }
            return DailyLearningPlan.Listening(lesson: lesson, active: activeListening, completion: completion, isRepeat: isRepeat)
        }

        let unfinished: [(DailyPractice, Date?)] = [
            (.vocabulary, words.active?.date),
            (.reading, activeReading?.updatedAt),
            (.listening, activeListening.map { state.learning.lastPracticeDate(for: $0) })
        ]
        let resume = unfinished.compactMap { kind, date in date.map { (kind: kind, date: $0) } }
            .max { $0.date < $1.date }?.kind
        let primary: DailyPractice?
        if let resume {
            primary = resume
        } else if selection.includesVocabulary, words.completed == nil, words.canPractice {
            primary = .vocabulary
        } else if completedReading == nil, completedListening == nil {
            let alternatives: [DailyPractice] = [selection.preferredAlternative, .reading, .listening]
            primary = alternatives.first { ($0 == .reading && reading != nil) || ($0 == .listening && listening != nil) }
        } else {
            primary = nil
        }
        return DailyLearningPlan(selection: selection, words: words, reading: reading, completedReading: completedReading,
                                 listening: listening, completedListening: completedListening, primary: primary)
    }

    private static func didFinish(_ date: Date?, during day: DateInterval) -> Bool {
        guard let date else { return false }
        return date >= day.start && date < day.end
    }

    private static func wordPlan(in state: StudyState, day: DateInterval, at now: Date) -> DailyLearningPlan.Words {
        let vocabulary = state.vocabulary
        let finished = vocabulary.sessions.compactMap { session -> DailyLearningPlan.WordGroup? in
            guard let date = session.completedAt, didFinish(date, during: day) else { return nil }
            return .init(id: session.id, cardCount: session.cards.count, cardIndex: session.cursor, date: date)
        } + vocabulary.runs.compactMap { run -> DailyLearningPlan.WordGroup? in
            guard let date = run.completedAt, didFinish(date, during: day) else { return nil }
            return .init(id: run.id, cardCount: run.group.entries.count, cardIndex: run.group.entries.count - 1, date: date)
        }
        let completed = finished.max { ($0.date, $0.id.uuidString) < ($1.date, $1.id.uuidString) }
        if let current = vocabulary.activeSession {
            let lastReview = current.cards.compactMap(\.reviewedAt).max() ?? current.startedAt
            let group = DailyLearningPlan.WordGroup(id: current.id, cardCount: current.cards.count, cardIndex: current.cursor,
                                                    date: max(lastReview, current.lastPracticedAt ?? current.startedAt))
            return .init(active: group, completed: completed,
                         reviewCount: current.cards.filter { !$0.isNew }.count, newCount: current.cards.filter(\.isNew).count)
        }
        if let current = vocabulary.activeRun {
            let count = current.group.entries.count
            let group = DailyLearningPlan.WordGroup(id: current.id, cardCount: count, cardIndex: current.cursor % max(1, count),
                                                    date: current.lastPracticedAt ?? current.startedAt)
            return .init(active: group, completed: completed, reviewCount: 0, newCount: 0)
        }
        let preview = completed == nil ? VocabularyUseCases.dailyPreview(in: state, at: now) : (review: 0, new: 0)
        return .init(active: nil, completed: completed, reviewCount: preview.review, newCount: preview.new)
    }

    private static func nextAlternative(readings: [ArticleProgress], lessons: [LessonCompletion], before day: Date) -> DailyPractice {
        guard let lastRead = readings.compactMap(\.completedAt).filter({ $0 < day }).max() else { return .reading }
        let lastListen = lessons.lazy.map(\.date).filter { $0 < day }.max()
        return lastListen.map { $0 > lastRead } == true ? .reading : .listening
    }

    private static func nextArticle(at difficulty: ArticleDifficulty, in readings: [ArticleProgress]) -> ArticleContent? {
        let candidates = ArticleCatalog.articles.filter { $0.difficulty == difficulty }
        let lastRead = Dictionary(grouping: readings.filter { $0.completedAt != nil }, by: { $0.article.key })
            .compactMapValues { $0.compactMap(\.completedAt).max() }
        return candidates.first { lastRead[$0.key] == nil }
            ?? candidates.min { (lastRead[$0.key] ?? .distantPast) < (lastRead[$1.key] ?? .distantPast) }
    }

    private static func nextLesson(completions: [LessonCompletion], attempts: [LearningAttempt]) -> ListeningLesson? {
        let lastCompletion = Dictionary(grouping: completions, by: \.lessonID)
            .compactMapValues { events in events.max { ($0.date, $0.id.uuidString) < ($1.date, $1.id.uuidString) } }
        let lessons = LearningCatalog.lessons
        if let fresh = lessons.first(where: { lastCompletion[$0.id] == nil }) { return fresh }
        let needsPractice = Set(attempts.lazy.filter { $0.origin == .microLesson && (!$0.correct || $0.assistance.usedHint) }.map(\.runID))
        let weak = lessons.filter { lesson in
            guard lesson.skill != .mixed, let completion = lastCompletion[lesson.id] else { return false }
            return needsPractice.contains(completion.id)
        }
        return (weak.isEmpty ? lessons : weak).min {
            (lastCompletion[$0.id]?.date ?? .distantPast) < (lastCompletion[$1.id]?.date ?? .distantPast)
        }
    }
}
