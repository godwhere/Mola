import Foundation

extension VocabularyState {
    /// All submissions remain in reviewLog. Concurrent submissions for one saved card
    /// contribute only once to scheduling; wall time and UUID give every device the same result.
    var effectiveReviewEvents: [VocabularyReviewEvent] {
        var seen = Set<UUID>()
        return reviewLog.sorted(by: Self.eventOrder).filter { seen.insert($0.cardID).inserted }
    }

    mutating func reconcileEvidence() {
        let events = effectiveReviewEvents.filter(\.isValid)
        let byCard = Dictionary(uniqueKeysWithValues: events.map { ($0.cardID, $0) })
        let firstByEntry = Dictionary(grouping: events, by: \.entryID).compactMapValues { $0.min(by: Self.eventOrder) }
        let snapshots = sessions.flatMap(\.cards).reduce(into: [UUID: VocabularyEntry]()) { $0[$1.id] = $1.entry }
        for index in sessions.indices {
            // Reconciliation joins valid snapshots; it does not repair corrupt archives.
            guard sessions[index].isValid else { continue }
            for cursor in sessions[index].cards.indices {
                var card = sessions[index].cards[cursor]
                if let introduction = firstByEntry[card.entry.id] {
                    card.isNew = (card.initiallyNew ?? card.isNew) && introduction.cardID == card.id
                        && memories[card.entry.id]?.legacyExposureAt == nil
                    if !card.isNew && card.phase == .study { card.phase = .recall }
                }
                if let event = byCard[card.id], event.sessionID == sessions[index].id, event.entryID == card.entry.id {
                    card.firstAnswerID = event.firstAnswerID
                    card.selectedChoiceID = event.firstAnswerID
                    card.usedHint = event.usedHint
                    card.requestedQuality = event.requestedQuality
                    card.effectiveQuality = event.effectiveQuality
                    card.reviewedAt = event.reviewedAt
                    card.nextReviewAt = event.nextReviewAt
                    card.phase = .finished
                }
                if card.isValid { sessions[index].cards[cursor] = card }
            }
            if let firstPending = sessions[index].cards.firstIndex(where: { $0.phase != .finished }) {
                sessions[index].cursor = firstPending
                sessions[index].completedAt = nil
            } else {
                sessions[index].cursor = sessions[index].cards.count - 1
                sessions[index].completedAt = max(sessions[index].startedAt,
                                                  sessions[index].cards.compactMap(\.reviewedAt).max() ?? sessions[index].startedAt)
            }
        }

        for (entryID, history) in Dictionary(grouping: events, by: \.entryID) {
            let ordered = history.sorted(by: Self.eventOrder)
            guard let first = ordered.first else { continue }
            let previous = memories[entryID]
            let source = snapshots[first.cardID]
            guard let entry = previous?.entry ?? source, entry.lexical?.isValid == true else { continue }
            var memory = VocabularyMemory(entryID: entryID, profileID: first.profileID, entry: entry,
                                          queuedAt: min(previous?.queuedAt ?? first.reviewedAt, first.reviewedAt), dueAt: first.reviewedAt)
            memory.legacyExposureAt = previous?.legacyExposureAt
            memory.legacySourceRunID = previous?.legacySourceRunID
            for event in ordered {
                VocabularyScheduler.apply(event.effectiveQuality, to: &memory, at: event.reviewedAt, eventID: event.id)
            }
            memories[entryID] = memory
        }
    }

    private static func eventOrder(_ lhs: VocabularyReviewEvent, _ rhs: VocabularyReviewEvent) -> Bool {
        lhs.reviewedAt == rhs.reviewedAt ? lhs.id.uuidString < rhs.id.uuidString : lhs.reviewedAt < rhs.reviewedAt
    }
}
