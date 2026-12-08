import Foundation

extension ReadingRun {
    mutating func setAnswer(_ answer: LearningAnswer?, questionID: String) throws {
        guard let question = set.questions.first(where: { $0.id == questionID }),
              answer.map(question.supports) ?? true else { throw ReadingTestError.invalidAnswer }
        draftAnswers[questionID] = answer
        if !question.kind.usesTextAnswer { rememberAnswer(for: questionID) }
    }

    mutating func rememberCurrentAnswer() {
        guard set.questions.indices.contains(questionIndex) else { return }
        rememberAnswer(for: set.questions[questionIndex].id)
    }

    mutating func rememberAnswer(for questionID: String) {
        if firstAnswers[questionID] == nil, let answer = draftAnswers[questionID], answer.hasContent {
            firstAnswers[questionID] = answer
        }
    }
}

extension ReadingState {
    mutating func begin(
        _ set: ReadingTestSet,
        profileID: UUID,
        at now: Date,
        id: UUID = UUID()
    ) throws -> UUID {
        if let activeRun {
            guard activeRun.set.id == set.id else { throw ReadingTestError.activeTestExists }
            return activeRun.id
        }
        try set.validateForRestore()
        guard !exposures.contains(where: { $0.runID == id }) else { throw ReadingTestError.invalidRecord }
        let run = ReadingRun(
            id: id, profileID: profileID, set: set, startedAt: now,
            deadline: now.addingTimeInterval(Double(set.limitSeconds)),
            previouslySeen: exposures.contains { $0.setID == set.id },
            lastObservedAt: now
        )
        activeRun = run
        exposures.append(run.exposure)
        return id
    }

    mutating func changeRun(
        _ id: UUID,
        at now: Date,
        _ change: (inout ReadingRun) throws -> Void
    ) throws {
        guard var run = activeRun, run.id == id, run.terminalReason(at: now) == nil
        else { throw ReadingTestError.testUnavailable }
        try change(&run)
        run.lastObservedAt = now
        activeRun = run
    }

    mutating func finish(
        _ id: UUID,
        completion: ReadingCompletion,
        at now: Date
    ) throws -> ReadingAttempt {
        if let existing = attempts.first(where: { $0.id == id }) { return existing }
        guard var run = activeRun, run.id == id else { throw ReadingTestError.testUnavailable }
        for question in run.set.questions {
            run.rememberAnswer(for: question.id)
        }
        let status = run.terminalReason(at: now) ?? (completion == .interrupted ? .interrupted : .submitted)
        let submitted = max(run.startedAt, min(run.deadline, max(run.lastObservedAt, now)))
        let elapsed = status == .timedOut ? run.set.limitSeconds : Int(submitted.timeIntervalSince(run.startedAt).rounded(.down))
        let attempt = ReadingAttempt(run: run, completion: status, submittedAt: submitted,
                                     elapsedSeconds: elapsed)
        activeRun = nil
        attempts.append(attempt)
        return attempt
    }
}

@MainActor
enum ReadingUseCases {
    static func beginTest(_ set: ReadingTestSet, in store: StudyStore, at now: Date = .now) throws -> UUID {
        _ = try submitIfDue(in: store, at: now)
        if let active = store.state.reading.activeRun {
            guard active.set.id == set.id else { throw ReadingTestError.activeTestExists }
            return active.id
        }
        let id = UUID()
        try store.update { state in
            _ = try state.reading.begin(set, profileID: state.profile.id, at: now, id: id)
        }
        return id
    }

    static func change(
        _ id: UUID,
        in store: StudyStore,
        at now: Date = .now,
        _ change: (inout ReadingRun) throws -> Void
    ) throws {
        if try submitIfDue(in: store, at: now) != nil { return }
        try store.update { state in try state.reading.changeRun(id, at: now, change) }
    }

    @discardableResult
    static func submitIfDue(in store: StudyStore, at now: Date = .now) throws -> ReadingAttempt? {
        guard let run = store.state.reading.activeRun, let reason = run.terminalReason(at: now) else { return nil }
        return try submit(run.id, completion: reason, in: store, at: now)
    }

    @discardableResult
    static func submit(
        _ id: UUID,
        completion: ReadingCompletion = .submitted,
        in store: StudyStore,
        at now: Date = .now
    ) throws -> ReadingAttempt {
        if let existing = store.state.reading.attempts.first(where: { $0.id == id }) { return existing }
        return try commitSubmission(id, completion: completion, in: store, at: now)
    }

    private static func commitSubmission(
        _ id: UUID, completion: ReadingCompletion, in store: StudyStore, at now: Date
    ) throws -> ReadingAttempt {
        var committed: ReadingAttempt?
        try store.update { state in
            let attempt = try state.reading.finish(id, completion: completion, at: now)
            state.activity.append(StudyActivity(
                id: attempt.id, kind: .reading, title: attempt.run.set.title,
                detail: "\(attempt.completion.title) · 答对 \(attempt.score)/\(attempt.run.set.questions.count)",
                date: attempt.submittedAt, context: .test
            ))
            enqueueMisses(from: attempt, in: &state.learning.reviewCards)
            committed = attempt
        }
        guard let committed else { throw ReadingTestError.testUnavailable }
        return committed
    }

    private static func enqueueMisses(from attempt: ReadingAttempt, in cards: inout [LearningReviewCard]) {
        let set = attempt.run.set
        for question in set.questions where !question.item.rule.accepts(attempt.run.draftAnswers[question.id]) {
            if let match = cards.firstIndex(where: { card in
                guard case let .reading(existing, questionID) = card.prompt else { return false }
                return existing.id == set.id && existing.version == set.version && questionID == question.id &&
                    existing.questions.first { $0.id == questionID }?.item.ruleVersion == question.item.ruleVersion
            }) {
                cards[match].dueAt = min(cards[match].dueAt, attempt.submittedAt)
            } else {
                cards.append(LearningReviewCard(
                    id: UUID(), prompt: .reading(set: set, questionID: question.id),
                    originalAttemptID: attempt.id, dueAt: attempt.submittedAt
                ))
            }
        }
    }
}
