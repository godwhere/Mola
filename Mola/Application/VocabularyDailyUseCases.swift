import Foundation

extension VocabularyUseCases {
    static func openDaily(in store: StudyStore, at now: Date = .now,
                          allowExtraNew: Bool = false, earlyReview: Bool = false) throws -> UUID? {
        if let active = store.state.vocabulary.activeSession { return active.id }
        // VocabularyHome presents the original saved flow until this older run is finished.
        if store.state.vocabulary.activeRun != nil { return nil }
        var state = store.state
        importLegacyExposures(in: &state, at: now)
        let calendar = state.profile.schedule(at: now).calendar
        guard let day = calendar.dateInterval(of: .day, for: now) else { throw LearningIssue.unavailable }
        let cards = dailyEntries(in: state, at: now, allowExtraNew: allowExtraNew, earlyReview: earlyReview)
            .map { VocabularyStudyCard(entry: $0.entry, isNew: $0.isNew) }
        guard !cards.isEmpty else { return nil }
        let id = UUID()
        let session = VocabularyDailySession(id: id, profileID: state.profile.id, startedAt: now,
                                             dayStart: day.start, dayEnd: day.end,
                                             mode: earlyReview ? .early : allowExtraNew ? .extra : .daily, cards: cards)
        try store.update {
            $0.vocabulary.memories = state.vocabulary.memories
            $0.vocabulary.sessions.append(session)
        }
        return id
    }

    static func dailyPreview(in state: StudyState, at now: Date) -> (review: Int, new: Int) {
        var preview = state
        importLegacyExposures(in: &preview, at: now)
        let entries = dailyEntries(in: preview, at: now)
        let new = entries.filter { $0.isNew }.count
        return (entries.count - new, new)
    }

    private static func dailyEntries(in state: StudyState, at now: Date,
                                     allowExtraNew: Bool = false, earlyReview: Bool = false) -> [(entry: VocabularyEntry, isNew: Bool)] {
        let vocabulary = state.vocabulary
        var cards = vocabulary.dueMemories(at: now).prefix(5).map { (entry: $0.entry, isNew: false) }
        if earlyReview {
            if cards.isEmpty {
                cards = vocabulary.memories.values.filter(\.hasBeenIntroduced)
                    .sorted { $0.dueAt == $1.dueAt ? $0.entryID < $1.entryID : $0.dueAt < $1.dueAt }
                    .prefix(5).map { (entry: $0.entry, isNew: false) }
            }
        } else if cards.count < 5 {
            let remaining = allowExtraNew ? 5 : max(0, vocabulary.settings.dailyNewLimit - newCountToday(in: state, at: now))
            guard remaining > 0 else { return cards }
            let queued = vocabulary.memories.values.filter { !$0.hasBeenIntroduced }
                .sorted { $0.queuedAt == $1.queuedAt ? $0.entryID < $1.entryID : $0.queuedAt < $1.queuedAt }.map(\.entry)
            var used = Set(cards.map { $0.entry.id })
            let limit = cards.count + min(5 - cards.count, remaining)
            for entry in queued + VocabularyCatalog.entries(settings: vocabulary.settings) {
                guard vocabulary.memories[entry.id]?.hasBeenIntroduced != true,
                      entry.lexical?.isValid == true, used.insert(entry.id).inserted else { continue }
                cards.append((entry, true))
                if cards.count == limit { break }
            }
        }
        return cards
    }

    static func newCountToday(in state: StudyState, at now: Date = .now) -> Int {
        let calendar = state.profile.schedule(at: now).calendar
        guard let day = calendar.dateInterval(of: .day, for: now) else { return 0 }
        return state.vocabulary.memories.values.filter {
            guard $0.legacyExposureAt == nil, let introduced = $0.introducedAt else { return false }
            return introduced >= day.start && introduced < day.end
        }.count
    }

    static func remainingNew(in state: StudyState) -> Int {
        let queued = state.vocabulary.memories.values.filter { !$0.hasBeenIntroduced }.map(\.entryID)
        let book = VocabularyCatalog.entries(settings: state.vocabulary.settings)
            .filter { state.vocabulary.memories[$0.id]?.hasBeenIntroduced != true }.map(\.id)
        return Set(queued + book).count
    }

    @discardableResult
    static func queue(entryID: String, in store: StudyStore, at now: Date = .now) throws -> Bool {
        try addToStudyPlan(entryIDs: [entryID], in: store, at: now) > 0
    }

    @discardableResult
    static func addToStudyPlan(_ entries: [VocabularyEntry], in store: StudyStore, at now: Date = .now) throws -> Int {
        try addToStudyPlan(entryIDs: Set(entries.map(\.id)), in: store, at: now)
    }

    private static func addToStudyPlan(entryIDs: Set<String>, in store: StudyStore, at now: Date) throws -> Int {
        let pending = entryIDs.subtracting(store.state.vocabulary.studyPlanEntryIDs)
        guard !pending.isEmpty else { return 0 }
        try store.update { state in
            for id in pending {
                guard let entry = VocabularyCatalog.entry(id: id), entry.lexical?.isValid == true else {
                    throw LearningIssue.unavailable
                }
                state.vocabulary.memories[id] = VocabularyMemory(entryID: id, profileID: state.profile.id,
                                                                  entry: entry, queuedAt: now, dueAt: now)
            }
        }
        return pending.count
    }

    static func saveSettings(_ settings: VocabularySettings, in store: StudyStore) throws {
        guard settings.isValid, let book = VocabularyCatalog.books.first(where: { $0.id == settings.bookID }),
              settings.themeID.map({ book.groupIDs.contains($0) }) ?? true else { throw LearningIssue.unavailable }
        guard settings != store.state.vocabulary.settings else { return }
        try store.update { $0.vocabulary.settings = settings }
    }

    static func startRecall(sessionID: UUID, cardID: UUID, in store: StudyStore) throws {
        try editDaily(sessionID, cardID: cardID, in: store) { card in
            guard card.phase == .study else { throw LearningIssue.unavailable }
            card.phase = .recall
        }
    }

    static func selectDaily(_ choiceID: String, sessionID: UUID, cardID: UUID, in store: StudyStore) throws {
        try editDaily(sessionID, cardID: cardID, in: store) { card in
            guard card.phase == .recall, card.entry.lexical?.exercise.choices.contains(where: { $0.id == choiceID }) == true else {
                throw LearningIssue.unavailable
            }
            card.selectedChoiceID = choiceID
        }
    }

    static func revealDaily(sessionID: UUID, cardID: UUID, usingHint: Bool = false, in store: StudyStore) throws {
        try editDaily(sessionID, cardID: cardID, in: store) { card in
            if card.phase == .feedback { return }
            guard card.phase == .recall, let exercise = card.entry.lexical?.exercise else { throw LearningIssue.unavailable }
            guard usingHint || card.selectedChoiceID != nil else { throw LearningIssue.unanswered }
            card.firstAnswerID = usingHint ? nil : card.selectedChoiceID
            card.usedHint = usingHint
            card.usageID = exercise.usageID
            card.phase = .feedback
        }
    }

    static func changeUsage(_ usageID: String, sessionID: UUID, cardID: UUID, in store: StudyStore) throws {
        try editDaily(sessionID, cardID: cardID, in: store) { card in
            guard card.phase == .study || card.phase == .feedback,
                  card.entry.lexical?.usages.contains(where: { $0.id == usageID }) == true else { throw LearningIssue.unavailable }
            card.usageID = usageID
        }
    }

    static func rateDaily(_ quality: ReviewQuality, sessionID: UUID, cardID: UUID,
                          in store: StudyStore, at now: Date = .now) throws {
        // A card ID is the submission identity. A delayed second tap cannot grade the next card.
        if store.state.vocabulary.reviewLog.contains(where: { $0.cardID == cardID }) { return }
        try store.update { state in
            guard let index = state.vocabulary.sessions.firstIndex(where: { $0.id == sessionID }),
                  state.vocabulary.sessions[index].completedAt == nil else { throw LearningIssue.unavailable }
            var session = state.vocabulary.sessions[index]
            guard var card = session.currentCard, card.id == cardID, card.phase == .feedback else { throw LearningIssue.unavailable }
            var memory = state.vocabulary.memories[card.entry.id]
                ?? VocabularyMemory(entryID: card.entry.id, profileID: state.profile.id, entry: card.entry,
                                    queuedAt: session.startedAt, dueAt: session.startedAt)
            let date = max(now, session.startedAt, memory.lastReviewedAt ?? session.startedAt)
            let elapsed = memory.lastReviewedAt.map { max(0, date.timeIntervalSince($0) / 86_400) } ?? 0
            let early = memory.hasBeenIntroduced && date < memory.dueAt
            let effective: ReviewQuality = card.isCorrect && !card.usedHint ? quality : .forgot
            let eventID = UUID()
            VocabularyScheduler.apply(effective, to: &memory, at: date, eventID: eventID)
            card.requestedQuality = quality
            card.effectiveQuality = effective
            card.reviewedAt = date
            card.nextReviewAt = memory.dueAt
            card.phase = .finished
            session.cards[session.cursor] = card
            session.lastPracticedAt = max(session.lastPracticedAt ?? session.startedAt, date)
            state.vocabulary.memories[card.entry.id] = memory
            state.vocabulary.reviewLog.append(VocabularyReviewEvent(
                id: eventID, profileID: state.profile.id, sessionID: sessionID, cardID: cardID, entryID: card.entry.id,
                firstAnswerID: card.firstAnswerID, correct: card.isCorrect, usedHint: card.usedHint,
                requestedQuality: quality, effectiveQuality: effective, reviewedAt: date, nextReviewAt: memory.dueAt,
                elapsedDays: elapsed, stabilityDays: memory.stabilityDays, schedulerVersion: VocabularyScheduler.version, isEarly: early
            ))
            if let pending = session.cards.firstIndex(where: { $0.phase != .finished }) {
                session.cursor = pending
            } else {
                session.cursor = session.cards.count - 1
                session.completedAt = date
                if !state.activity.contains(where: { $0.id == session.id }) {
                    let new = session.cards.filter(\.isNew).count
                    state.activity.append(StudyActivity(id: session.id, kind: .vocabulary, title: "单词学习",
                                                       detail: "学习 \(session.cards.count) 个用法 · 回忆正确 \(session.correct)",
                                                       date: date, context: new > 0 ? .foundation : .review))
                }
            }
            state.vocabulary.sessions[index] = session
            state.vocabulary.reconcileEvidence()
        }
    }

    static func favorite(_ entry: VocabularyEntry, in store: StudyStore, at now: Date = .now) throws {
        try FavoriteUseCases.save([.word(entry, at: now)], in: store)
    }

    static func isFavorite(_ entry: VocabularyEntry, in store: StudyStore) -> Bool {
        FavoriteUseCases.contains(.word(entry.id), in: store)
    }

    static func favoriteIDs(in store: StudyStore) -> Set<String> {
        Set(store.state.learning.expressions.compactMap { item in
            guard case let .word(id) = item.favoriteTarget else { return nil }
            return id
        })
    }

    static func toggleFavorite(_ entry: VocabularyEntry, in store: StudyStore) throws {
        try FavoriteUseCases.toggle(.word(entry), in: store)
    }

    private static func editDaily(_ sessionID: UUID, cardID: UUID, in store: StudyStore,
                                  _ change: (inout VocabularyStudyCard) throws -> Void) throws {
        try store.update { state in
            guard let index = state.vocabulary.sessions.firstIndex(where: { $0.id == sessionID }),
                  state.vocabulary.sessions[index].completedAt == nil else { throw LearningIssue.unavailable }
            let cursor = state.vocabulary.sessions[index].cursor
            guard state.vocabulary.sessions[index].cards[cursor].id == cardID else { throw LearningIssue.unavailable }
            try change(&state.vocabulary.sessions[index].cards[cursor])
            let session = state.vocabulary.sessions[index]
            state.vocabulary.sessions[index].lastPracticedAt = max(session.lastPracticedAt ?? session.startedAt, .now)
        }
    }

    private static func importLegacyExposures(in state: inout StudyState, at now: Date) {
        for run in state.vocabulary.runs {
            guard let completion = run.completedAt else { continue }
            for oldEntry in run.group.entries {
                guard state.vocabulary.memories[oldEntry.id]?.hasBeenIntroduced != true,
                      let entry = VocabularyCatalog.entry(id: oldEntry.id), entry.lexical?.isValid == true else { continue }
                var memory = state.vocabulary.memories[entry.id]
                    ?? VocabularyMemory(entryID: entry.id, profileID: state.profile.id, entry: entry, queuedAt: completion, dueAt: now)
                memory.legacyExposureAt = completion
                memory.legacySourceRunID = run.id
                memory.dueAt = min(memory.dueAt, now)
                state.vocabulary.memories[entry.id] = memory
            }
        }
    }
}
