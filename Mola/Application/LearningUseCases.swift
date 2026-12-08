import Foundation

enum LessonStage: Int, CaseIterable {
    case goal, firstAttempt, spotChange, explain, transfer, finish

    var label: String {
        switch self {
        case .goal: "明确目标"
        case .firstAttempt: "独立尝试"
        case .spotChange: "找出变化"
        case .explain: "解释答案"
        case .transfer: "新题检验"
        case .finish: "结束并衔接"
        }
    }
}

enum ListeningAction {
    case play
    case viewTranscript
    case hint
    case adjustPlayback
}

enum LearningIssue: LocalizedError {
    case unavailable, unanswered, listenFirst, playbackUsed, playbackInProgress, timedOut

    var errorDescription: String? {
        switch self {
        case .unavailable: "找不到这次练习。请返回后重新打开。"
        case .unanswered: "请完成当前题目。"
        case .listenFirst: "先听音频，再提交答案。"
        case .playbackUsed: "本次已使用一次播放机会。"
        case .playbackInProgress: "请等音频播完，再提交本次答案。"
        case .timedOut: "本次限制时间已结束，已保留的答案可以提交。"
        }
    }
}

extension LessonRun {
    var stage: LessonStage { LessonStage(rawValue: step) ?? .goal }
    var skill: ListeningSkill { LearningCatalog.lesson(id: catalogID)?.skill ?? .correction }
    var strictPlayback: Bool { stage == .transfer || (skill == .mixed && stage == .firstAttempt) }
    var visibleStep: Int {
        if skill == .mixed { return stage == .finish ? 3 : step + 1 }
        return skill != .correction && step >= LessonStage.transfer.rawValue ? step : step + 1
    }
    var numberOfSteps: Int { skill == .correction ? 6 : (skill == .mixed ? 3 : 5) }

    var currentMaterial: ListeningMaterial { stage == .transfer ? transfer : primary }

    var stageQuestions: [LearningQuestion] {
        switch stage {
        case .firstAttempt: skill == .mixed ? primary.questions : Array(primary.questions.prefix(1))
        case .spotChange: skill == .correction ? Array(primary.questions.dropFirst(1).prefix(1)) : []
        case .explain: skill == .correction ? Array(primary.questions.dropFirst(2)) : []
        case .transfer: transfer.questions
        case .goal, .finish: []
        }
    }
}

extension LearningState {
    mutating func startLesson(id: UUID = UUID(), at now: Date, repeatCompleted: Bool = false) -> UUID {
        startLesson(LearningCatalog.lessons[0], id: id, at: now, repeatCompleted: repeatCompleted)
    }

    mutating func startLesson(_ lesson: ListeningLesson, id: UUID = UUID(), at now: Date, repeatCompleted: Bool = false) -> UUID {
        if let run = lessonRun(for: lesson.id), run.completedAt == nil || !repeatCompleted { return run.id }
        let fresh = lesson.transfers.first { !hasSeen($0) }
        let transfer = fresh ?? lesson.transfers.first ?? lesson.primary
        saveLessonRun(LessonRun(
            id: id, version: lesson.version, startedAt: now,
            primary: lesson.primary, transfer: transfer, transferPreviouslySeen: hasSeen(transfer), lessonID: lesson.id
        ))
        return id
    }

    mutating func applyLessonSupport(_ action: ListeningAction, runID: UUID, at now: Date) throws {
        guard var run = lessonRun(id: runID), run.stage != .goal, run.stage != .finish else {
            throw LearningIssue.unavailable
        }
        var help = run.assistance[run.step, default: StudyAssistance()]
        if run.strictPlayback, help.playCount > 0 || action != .play { throw LearningIssue.playbackUsed }
        help.apply(action)
        run.assistance[run.step] = help
        expose(run.currentMaterial, runID: run.id, origin: .microLesson, at: now)
        saveLessonRun(run, practicedAt: now)
    }

    mutating func saveLessonDraft(_ answer: LearningAnswer?, questionID: String, runID: UUID) throws {
        guard var run = lessonRun(id: runID), run.attemptIDs[questionID] == nil,
              let index = run.stageQuestions.firstIndex(where: { $0.id == questionID }) else { throw LearningIssue.unavailable }
        run.draftAnswers[questionID] = answer
        if run.skill == .mixed { run.cursor = index }
        saveLessonRun(run, practicedAt: .now)
    }

    mutating func selectLessonQuestion(_ position: Int, runID: UUID) throws {
        guard var run = lessonRun(id: runID), run.skill == .mixed,
              run.stageQuestions.indices.contains(position) else { throw LearningIssue.unavailable }
        run.cursor = position
        saveLessonRun(run, practicedAt: .now)
    }

    @discardableResult
    mutating func submitLessonQuestion(
        questionID: String, runID: UUID, profileID: UUID, id: UUID = UUID(), at now: Date
    ) throws -> LearningAttempt {
        guard let run = lessonRun(id: runID), run.skill != .mixed else { throw LearningIssue.unavailable }
        return try recordLessonQuestion(questionID: questionID, runID: runID, profileID: profileID, id: id, at: now)
    }

    mutating func submitCombinedLesson(runID: UUID, profileID: UUID, timeZoneID: String, at now: Date) throws -> LessonCompletion? {
        if let completion = completions.first(where: { $0.id == runID }) { return completion }
        guard let run = lessonRun(id: runID), run.skill == .mixed, run.stage == .firstAttempt,
              run.stageQuestions.allSatisfy({ run.draftAnswers[$0.id]?.hasContent == true }) else {
            throw LearningIssue.unanswered
        }
        for question in run.stageQuestions {
            _ = try recordLessonQuestion(questionID: question.id, runID: runID, profileID: profileID, id: UUID(), at: now)
        }
        return try advanceLesson(runID: runID, profileID: profileID, timeZoneID: timeZoneID, at: now)
    }

    private mutating func recordLessonQuestion(
        questionID: String, runID: UUID, profileID: UUID, id: UUID, at now: Date
    ) throws -> LearningAttempt {
        guard var run = lessonRun(id: runID),
              let question = run.stageQuestions.first(where: { $0.id == questionID }) else { throw LearningIssue.unavailable }
        if let attempt = attempts.first(where: { $0.id == run.attemptIDs[questionID] }) { return attempt }
        guard let answer = run.draftAnswers[questionID], answer.hasContent else { throw LearningIssue.unanswered }

        let material = run.currentMaterial
        let help = run.assistance[run.step, default: StudyAssistance()]
        if run.stage == .firstAttempt || run.stage == .transfer {
            guard help.playCount > 0 || help.openedTranscript else { throw LearningIssue.listenFirst }
        }
        let evidence: LearningEvidence
        if seenOutsideRun(material, runID: run.id) {
            evidence = .previouslySeen
        } else if help.receivedHelp || run.stage == .spotChange || run.stage == .explain {
            evidence = .assisted
        } else {
            evidence = .independent
        }
        let attempt = LearningAttempt(
            id: id, runID: run.id, profileID: profileID, origin: .microLesson, mode: .study,
            material: material, question: question, answer: answer, correct: question.rule.accepts(answer),
            evidence: evidence, assistance: help, startedAt: run.startedAt, submittedAt: max(now, run.startedAt)
        )
        expose(material, runID: run.id, origin: .microLesson, at: now)
        attempts.append(attempt)
        run.attemptIDs[questionID] = attempt.id
        saveLessonRun(run, practicedAt: now)
        return attempt
    }

    @discardableResult
    mutating func advanceLesson(runID: UUID, profileID: UUID, timeZoneID: String, at now: Date) throws -> LessonCompletion? {
        if let completion = completions.first(where: { $0.id == runID }) { return completion }
        guard var run = lessonRun(id: runID) else { throw LearningIssue.unavailable }
        guard run.stageQuestions.allSatisfy({ run.attemptIDs[$0.id] != nil }) else { throw LearningIssue.unanswered }

        if run.skill == .mixed && run.stage == .firstAttempt {
            run.step = LessonStage.finish.rawValue
        } else if run.skill != .correction && run.stage == .spotChange {
            run.step = LessonStage.transfer.rawValue
        } else {
            run.step += 1
        }
        if run.stage == .transfer {
            let lesson = LearningCatalog.lesson(id: run.catalogID)
            if let lesson, lesson.version == run.version,
               let fresh = lesson.transfers.first(where: { !hasSeen($0) }) {
                run.transfer = fresh
                run.transferPreviouslySeen = false
            } else {
                run.transferPreviouslySeen = hasSeen(run.transfer)
            }
        }
        if run.stage == .spotChange || run.stage == .explain {
            run.assistance[run.step, default: StudyAssistance()].openedTranscript = true
        }
        guard run.stage == .finish else {
            saveLessonRun(run, practicedAt: now)
            return nil
        }

        let completedAt = max(now, run.startedAt)
        let completion = LessonCompletion(
            id: run.id, profileID: profileID, lessonID: run.catalogID, lessonVersion: run.version,
            date: completedAt, timeZoneID: timeZoneID, dayKey: Self.dayKey(for: completedAt, timeZoneID: timeZoneID)
        )
        completions.append(completion)
        if !rewards.contains(where: { $0.profileID == profileID && $0.lessonID == completion.lessonID }) {
            rewards.append(LessonReward(
                id: completion.id, profileID: profileID, completionID: completion.id,
                lessonID: completion.lessonID, ruleVersion: 1, experience: 10
            ))
        }
        let reviewIDs = run.skill == .mixed ? run.primary.questions.map(\.id) :
            run.primary.questions.prefix(1).map(\.id) + run.transfer.questions.map(\.id)
        let reviewAttempts = attempts.filter { $0.runID == runID && reviewIDs.contains($0.question.id) }
        for attempt in reviewAttempts {
            addReview(for: attempt, at: attempt.correct ? completedAt.addingTimeInterval(86_400) : completedAt)
        }
        run.completedAt = completedAt
        saveLessonRun(run, practicedAt: completedAt)
        return completion
    }

    mutating func startListening(
        material: ListeningMaterial, mode: ListeningMode, id: UUID = UUID(), at now: Date, timeLimit: TimeInterval
    ) -> UUID {
        openListening(material: material, mode: mode, rules: nil, id: id, at: now, timeLimit: timeLimit)
    }

    mutating func startListeningTest(_ test: ListeningTest, id: UUID = UUID(), at now: Date) -> UUID {
        openListening(material: test.material, mode: .timed, rules: test.rules, id: id,
                      at: now, timeLimit: TimeInterval(test.rules.durationSeconds))
    }

    private mutating func openListening(
        material: ListeningMaterial, mode: ListeningMode, rules: ListeningTestRules?,
        id: UUID, at now: Date, timeLimit: TimeInterval
    ) -> UUID {
        if let active = listeningRuns.last(where: {
            $0.material.id == material.id && $0.mode == mode && $0.testRules == rules && $0.submittedAt == nil
        }) {
            return active.id
        }
        let run = ListeningRun(
            id: id, material: material, mode: mode, startedAt: now,
            deadline: mode == .timed ? now.addingTimeInterval(timeLimit) : nil,
            lastInteractionAt: now, materialPreviouslySeen: hasSeen(material), testRules: rules
        )
        listeningRuns.append(run)
        expose(material, runID: run.id, origin: .professional, at: now)
        return run.id
    }

    mutating func saveListeningDraft(_ answer: LearningAnswer?, questionID: String, runID: UUID, at now: Date) throws {
        let index = try activeListeningIndex(runID: runID, at: now)
        guard let questionIndex = listeningRuns[index].material.questions.firstIndex(where: { $0.id == questionID }) else {
            throw LearningIssue.unavailable
        }
        listeningRuns[index].draftAnswers[questionID] = answer
        listeningRuns[index].questionIndex = questionIndex
        listeningRuns[index].lastInteractionAt = max(listeningRuns[index].lastInteractionAt, now)
    }

    mutating func selectListeningQuestion(_ questionIndex: Int, runID: UUID, at now: Date) throws {
        let index = try activeListeningIndex(runID: runID, at: now)
        guard listeningRuns[index].material.questions.indices.contains(questionIndex) else { throw LearningIssue.unavailable }
        listeningRuns[index].questionIndex = questionIndex
        listeningRuns[index].lastInteractionAt = max(listeningRuns[index].lastInteractionAt, now)
    }

    mutating func applyListeningSupport(_ action: ListeningAction, runID: UUID, at now: Date) throws {
        let index = try activeListeningIndex(runID: runID, at: now)
        let run = listeningRuns[index]
        if run.mode == .timed, run.assistance.playCount > 0 || action != .play { throw LearningIssue.playbackUsed }
        listeningRuns[index].assistance.apply(action)
        if run.isTest && action == .play { listeningRuns[index].playbackFinished = false }
        listeningRuns[index].lastInteractionAt = max(listeningRuns[index].lastInteractionAt, now)
        expose(run.material, runID: runID, origin: .professional, at: now)
    }

    mutating func finishTestPlayback(runID: UUID, at now: Date) throws {
        let index = try activeListeningIndex(runID: runID, at: now)
        guard listeningRuns[index].isTest, listeningRuns[index].assistance.playCount == 1 else {
            throw LearningIssue.unavailable
        }
        listeningRuns[index].playbackFinished = true
        listeningRuns[index].lastInteractionAt = max(listeningRuns[index].lastInteractionAt, now)
    }

    @discardableResult
    mutating func submitListening(
        runID: UUID, profileID: UUID, at now: Date,
        timeExpiredByMonotonicClock: Bool = false, allowIncompleteTimedSubmission: Bool = false,
        interruption: ListeningInterruption? = nil,
        generateID: () -> UUID = UUID.init
    ) throws -> ListeningRun {
        guard let index = listeningRuns.firstIndex(where: { $0.id == runID }) else { throw LearningIssue.unavailable }
        var run = listeningRuns[index]
        if run.submittedAt != nil { return run }
        let recordedAt = max(now, run.lastInteractionAt)
        let expired = run.mode == .timed && (run.remaining(at: now) == 0 || timeExpiredByMonotonicClock)
        if !expired && interruption == nil && !(run.mode == .timed && allowIncompleteTimedSubmission) {
            guard run.material.questions.allSatisfy({ run.draftAnswers[$0.id]?.hasContent == true }) else {
                throw LearningIssue.unanswered
            }
            guard run.assistance.playCount > 0 || run.assistance.openedTranscript else { throw LearningIssue.listenFirst }
        }
        if run.isTest && !expired && interruption == nil && run.playbackFinished != true {
            throw run.assistance.playCount == 0 ? LearningIssue.listenFirst : LearningIssue.playbackInProgress
        }
        run.materialPreviouslySeen = run.materialPreviouslySeen || seenOutsideRun(run.material, runID: run.id)
        let evidence: LearningEvidence
        if run.materialPreviouslySeen {
            evidence = .previouslySeen
        } else if run.assistance.receivedHelp || run.assistance.playCount == 0 || interruption != nil {
            evidence = .assisted
        } else {
            evidence = .independent
        }
        for question in run.material.questions {
            let answer = run.draftAnswers[question.id]
            let attempt = LearningAttempt(
                id: generateID(), runID: run.id, profileID: profileID, origin: .professional, mode: run.mode,
                material: run.material, question: question, answer: answer, correct: question.rule.accepts(answer),
                evidence: evidence, assistance: run.assistance, startedAt: run.startedAt, submittedAt: recordedAt
            )
            attempts.append(attempt)
            run.attemptIDs.append(attempt.id)
            if let answer, answer.hasContent, !attempt.correct { addReview(for: attempt, at: recordedAt) }
        }
        expose(run.material, runID: run.id, origin: .professional, at: now)
        run.timeExpired = expired
        run.clockMovedBackward = now < run.lastInteractionAt
        run.interruption = interruption
        run.submittedAt = recordedAt
        listeningRuns[index] = run
        return run
    }

    mutating func addReview(for attempt: LearningAttempt, id: UUID = UUID(), at date: Date) {
        if let index = reviewCards.firstIndex(where: { card in
            guard case let .listening(_, question) = card.prompt else { return false }
            return question.id == attempt.question.id && question.version == attempt.question.version
        }) {
            reviewCards[index].dueAt = min(reviewCards[index].dueAt, date)
            return
        }
        reviewCards.append(LearningReviewCard(
            id: id, prompt: .listening(material: attempt.material, question: attempt.question),
            originalAttemptID: attempt.id, dueAt: date
        ))
    }

    mutating func saveExpression(
        text: String, note: String, sourceTitle: String, sourceActivityID: UUID?, id: UUID = UUID(), at date: Date
    ) throws {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw LearningIssue.unanswered }
        guard !expressions.contains(where: {
            $0.favoriteTarget == nil && $0.text.caseInsensitiveCompare(text) == .orderedSame && $0.sourceActivityID == sourceActivityID
        }) else { return }
        expressions.append(StudyExpression(
            id: id, text: text, note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            sourceTitle: sourceTitle, sourceActivityID: sourceActivityID, createdAt: date
        ))
    }

    mutating func addReview(for expression: StudyExpression, id: UUID = UUID(), at date: Date) -> UUID {
        if let card = reviewCards.first(where: { card in
            guard case let .expression(value) = card.prompt else { return false }
            return value.id == expression.id
        }) {
            return card.id
        }
        reviewCards.append(LearningReviewCard(
            id: id, prompt: .expression(expression), originalAttemptID: expression.sourceActivityID, dueAt: date
        ))
        return id
    }

    @discardableResult
    mutating func submitReview(
        cardID: UUID, expectedRepetitions: Int, answer: LearningAnswer?, quality: ReviewQuality, id: UUID = UUID(), at now: Date
    ) throws -> LearningReviewLog {
        guard let index = reviewCards.firstIndex(where: { $0.id == cardID }) else { throw LearningIssue.unavailable }
        let card = reviewCards[index]
        if let logged = reviewLog.last(where: { $0.card.id == cardID && $0.card.repetitions == expectedRepetitions }) {
            return logged
        }
        guard card.repetitions == expectedRepetitions else { throw LearningIssue.unavailable }
        let next = now.addingTimeInterval(quality.interval(repetitions: card.repetitions + 1))
        let entry = LearningReviewLog(
            id: id, card: card, recalledAnswer: answer, quality: quality, reviewedAt: now, nextReviewAt: next, schedulerVersion: 1
        )
        reviewCards[index].repetitions += 1
        reviewCards[index].dueAt = next
        reviewLog.append(entry)
        return entry
    }

    func hasSeen(_ material: ListeningMaterial) -> Bool {
        exposures.contains { $0.materialID == material.id }
    }

    mutating func observeCourseResource(_ material: ListeningMaterial, at date: Date) {
        guard !exposures.contains(where: { $0.materialID == material.id && $0.origin == .review }) else { return }
        expose(material, runID: UUID(), origin: .review, at: date)
    }

    static func dayKey(for date: Date, timeZoneID: String) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZoneID) ?? .gmt
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    private func activeListeningIndex(runID: UUID, at now: Date) throws -> Int {
        guard let index = listeningRuns.firstIndex(where: { $0.id == runID && $0.submittedAt == nil }) else {
            throw LearningIssue.unavailable
        }
        guard listeningRuns[index].remaining(at: now) != 0 else { throw LearningIssue.timedOut }
        return index
    }

    func seenOutsideRun(_ material: ListeningMaterial, runID: UUID) -> Bool {
        exposures.contains { $0.materialID == material.id && $0.runID != runID }
    }

    private mutating func expose(_ material: ListeningMaterial, runID: UUID, origin: LearningOrigin, at date: Date) {
        guard !exposures.contains(where: { $0.materialID == material.id && $0.runID == runID }) else { return }
        exposures.append(ContentExposure(
            materialID: material.id, contentVersion: material.version, runID: runID, origin: origin, date: date
        ))
    }
}

extension StudyAssistance {
    fileprivate mutating func apply(_ action: ListeningAction) {
        switch action {
        case .play: playCount += 1
        case .viewTranscript: openedTranscript = true
        case .hint: usedHint = true
        case .adjustPlayback: adjustedPlayback = true
        }
    }
}

@MainActor
func saveStudyExpression(
    in store: StudyStore, text: String, note: String = "", sourceTitle: String,
    sourceActivityID: UUID? = nil, date: Date = .now
) throws {
    try store.update { state in
        try state.learning.saveExpression(text: text, note: note, sourceTitle: sourceTitle, sourceActivityID: sourceActivityID, at: date)
    }
}
