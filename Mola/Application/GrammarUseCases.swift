import Foundation

extension GrammarState {
    mutating func begin(
        _ lesson: GrammarLesson, mode: GrammarMode, profileID: UUID,
        questionIDs proposed: [String]? = nil, reviewScope: GrammarReviewScope? = nil,
        at now: Date, id: UUID = UUID()
    ) throws -> UUID {
        let active = runs.filter {
            $0.lesson.id == lesson.id && $0.mode == mode && $0.completedAt == nil &&
                (mode != .review || $0.lesson.version == lesson.version)
        }
        if let current = active.last(where: { $0.reviewScope == reviewScope }) { return current.id }
        if mode == .review, let proposed, let shared = active.last(where: { Set($0.questionIDs) == Set(proposed) }) {
            return shared.id
        }
        let questionIDs = proposed ?? (mode == .short ? Array(lesson.questions.prefix(2).map(\.id)) : lesson.questions.map(\.id))
        let run = GrammarRun(id: id, profileID: profileID, lesson: lesson, mode: mode, questionIDs: questionIDs,
                             startedAt: now, reviewScope: reviewScope)
        guard run.isValid, !runs.contains(where: { $0.id == id }) else { throw GrammarError.unavailable }
        runs.append(run)
        return id
    }

    mutating func beginMistakeReview(for lesson: GrammarLesson, profileID: UUID, at now: Date) throws -> UUID {
        if let active = activeMistakeReview(for: lesson) {
            if active.stage == .lesson { try beginExercises(runID: active.id) }
            return active.id
        }
        let ids = pendingMistakeIDs(for: lesson)
        guard !ids.isEmpty else { throw GrammarError.unavailable }
        let id = try begin(lesson, mode: .review, profileID: profileID, questionIDs: ids,
                           reviewScope: .lessonMistakes, at: now)
        try beginExercises(runID: id)
        return id
    }

    mutating func beginExercises(runID: UUID) throws {
        try edit(runID) { run in
            guard run.stage == .lesson else { return }
            run.stage = .questions
        }
    }

    mutating func select(_ optionID: String, questionID: String, runID: UUID) throws {
        try edit(runID) { run in
            guard run.stage == .questions, let question = run.currentQuestion, question.id == questionID,
                  question.options.contains(where: { $0.id == optionID }) else { throw GrammarError.invalidAnswer }
            guard run.response(for: questionID) == nil else { throw GrammarError.alreadyAnswered }
            run.selections[questionID] = optionID
        }
    }

    mutating func useSupport(questionID: String, runID: UUID, explanation: Bool) throws {
        try edit(runID) { run in
            guard run.stage == .questions, run.currentQuestion?.id == questionID else { throw GrammarError.unavailable }
            guard run.response(for: questionID) == nil else { return }
            if explanation {
                if !run.explanationQuestionIDs.contains(questionID) { run.explanationQuestionIDs.append(questionID) }
            } else if !run.hintQuestionIDs.contains(questionID) { run.hintQuestionIDs.append(questionID) }
        }
    }

    @discardableResult
    mutating func submitAnswer(questionID: String, runID: UUID, at now: Date) throws -> GrammarResponse {
        if let response = run(id: runID)?.response(for: questionID) { return response }
        var saved: GrammarResponse?
        try edit(runID) { run in
            guard run.stage == .questions, run.currentQuestion?.id == questionID else { throw GrammarError.unavailable }
            guard let optionID = run.selections[questionID] else { throw GrammarError.answerRequired }
            let response = GrammarResponse(questionID: questionID, optionID: optionID,
                                           assisted: run.hasSupport(for: questionID), answeredAt: max(run.startedAt, now))
            run.responses.append(response)
            saved = response
        }
        guard let saved else { throw GrammarError.unavailable }
        return saved
    }

    mutating func advance(questionID: String, runID: UUID) throws {
        try edit(runID) { run in
            // A repeated tap belongs to the previous question, never to the next one.
            guard run.stage == .questions, run.currentQuestion?.id == questionID else { return }
            guard run.response(for: questionID) != nil else { throw GrammarError.answerRequired }
            if run.questionIndex + 1 < run.questionIDs.count { run.questionIndex += 1 }
            else { run.stage = .transfer }
        }
    }

    mutating func saveTransfer(_ text: String, runID: UUID) throws {
        try edit(runID) { run in
            guard run.stage == .transfer, text.utf8.count <= 8_000 else { throw GrammarError.invalidAnswer }
            run.transferText = text
        }
    }

    mutating func showTransferReference(runID: UUID) throws {
        try edit(runID) { run in
            guard run.stage == .transfer else { throw GrammarError.unavailable }
            run.transferReferenceViewed = true
        }
    }

    @discardableResult
    mutating func finish(runID: UUID, at now: Date) throws -> GrammarRun {
        guard let index = runs.firstIndex(where: { $0.id == runID }) else { throw GrammarError.unavailable }
        if runs[index].completedAt != nil { return runs[index] }
        var run = runs[index]
        guard run.stage == .transfer, run.responses.count == run.questionIDs.count else { throw GrammarError.answerRequired }
        run.completedAt = max(now, run.responses.map(\.answeredAt).max() ?? run.startedAt)
        run.stage = .completed
        guard run.isValid else { throw GrammarError.unavailable }
        runs[index] = run
        reconcileReviews()
        return run
    }

    private mutating func edit(_ id: UUID, _ change: (inout GrammarRun) throws -> Void) throws {
        guard let index = runs.firstIndex(where: { $0.id == id && $0.completedAt == nil }) else { throw GrammarError.unavailable }
        var candidate = runs[index]
        try change(&candidate)
        guard candidate.isValid else { throw GrammarError.invalidAnswer }
        runs[index] = candidate
    }
}

@MainActor
enum GrammarUseCases {
    static func open(_ lesson: GrammarLesson, mode: GrammarMode = .full, in store: StudyStore, at now: Date = .now) throws -> UUID {
        var id: UUID?
        try store.update { state in id = try state.grammar.begin(lesson, mode: mode, profileID: state.profile.id, at: now) }
        guard let id else { throw GrammarError.unavailable }
        return id
    }

    static func openShort(in store: StudyStore, at now: Date = .now) throws -> UUID {
        if let current = store.state.grammar.activeShortRun { return current.id }
        let due = store.state.grammar.dueCards(at: now).first
        let lesson = due?.lesson ?? GrammarCatalog.lessons.first { lesson in
            !store.state.grammar.runs.contains { $0.lesson.id == lesson.id && $0.completedAt != nil }
        } ?? GrammarCatalog.lessons.min { left, right in
            let leftDate = store.state.grammar.runs.last { $0.lesson.id == left.id && $0.completedAt != nil }?.completedAt ?? .distantPast
            let rightDate = store.state.grammar.runs.last { $0.lesson.id == right.id && $0.completedAt != nil }?.completedAt ?? .distantPast
            return leftDate < rightDate
        }
        guard let lesson else { throw GrammarError.unavailable }
        let priorityIDs = due?.questionIDs ?? []
        let selected = Array((priorityIDs + lesson.questions.map(\.id).filter { !priorityIDs.contains($0) }).prefix(max(2, min(3, priorityIDs.count))))
        var id: UUID?
        try store.update { state in
            id = try state.grammar.begin(lesson, mode: .short, profileID: state.profile.id, questionIDs: selected, at: now)
        }
        guard let id else { throw GrammarError.unavailable }
        return id
    }

    static func beginReview(cardID: UUID, in store: StudyStore, at now: Date = .now) throws -> UUID {
        var id: UUID?
        try store.update { state in
            state.grammar.reconcileReviews()
            guard let card = state.grammar.reviews.first(where: { $0.id == cardID && $0.resolvedAt == nil }) else {
                throw GrammarError.unavailable
            }
            id = try state.grammar.begin(card.lesson, mode: .review, profileID: state.profile.id, questionIDs: card.questionIDs, at: now)
        }
        guard let id else { throw GrammarError.unavailable }
        return id
    }

    static func beginMistakeReview(for lesson: GrammarLesson, in store: StudyStore, at now: Date = .now) throws -> UUID {
        var id: UUID?
        try store.update { state in
            id = try state.grammar.beginMistakeReview(for: lesson, profileID: state.profile.id, at: now)
        }
        guard let id else { throw GrammarError.unavailable }
        return id
    }

    static func finish(runID: UUID, in store: StudyStore, at now: Date = .now) throws {
        if store.state.grammar.run(id: runID)?.completedAt != nil { return }
        try store.update { state in
            let run = try state.grammar.finish(runID: runID, at: now)
            let context: StudyActivity.Context = run.mode == .short ? .learning : (run.mode == .review ? .review : .foundation)
            if !state.activity.contains(where: { $0.id == run.id }) {
                state.activity.append(StudyActivity(
                    id: run.id, kind: .grammar, title: run.lesson.title,
                    detail: "\(run.title) · 答对 \(run.correctCount)/\(run.questionIDs.count) · 独立答对 \(run.independentCorrectCount)",
                    date: run.completedAt ?? now, context: context
                ))
            }
        }
    }
}
