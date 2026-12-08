import Foundation

@MainActor
enum WritingUseCases {
    static func open(_ task: WritingTask, revising previousID: UUID? = nil, in store: StudyStore, at now: Date = .now) throws -> UUID {
        try submitExpired(in: store, at: now)
        if let active = store.state.writing.drafts.first(where: { $0.task.id == task.id && $0.previousID == previousID }) {
            return active.id
        }
        let startFrom: WritingInput
        if let previousID {
            guard let original = store.state.writing.attempts.first(where: { $0.id == previousID && !$0.isRevision }),
                  original.task == task, now >= original.submittedAt else { throw WritingIssue.missing }
            startFrom = original.input
        } else {
            startFrom = WritingInput()
        }
        let draft = WritingDraft(
            id: UUID(), ownerID: store.state.profile.id, task: task, previousID: previousID,
            startedAt: now, deadline: previousID == nil ? now.addingTimeInterval(Double(task.timeLimit)) : nil,
            changedAt: now, input: startFrom
        )
        try store.update { $0.writing.drafts.append(draft) }
        return draft.id
    }

    static func save(_ input: WritingInput, id: UUID, editedAt: Date, in store: StudyStore) throws {
        guard input.isValid else { throw WritingIssue.tooLong }
        guard let draft = store.state.writing.drafts.first(where: { $0.id == id }), input != draft.input else { return }
        guard editedAt >= draft.changedAt, draft.deadline.map({ editedAt <= $0 }) ?? true else {
            throw WritingIssue.expired
        }
        try store.update { state in
            guard let index = state.writing.drafts.firstIndex(where: { $0.id == id }) else { throw WritingIssue.missing }
            state.writing.drafts[index].input = input
            state.writing.drafts[index].changedAt = editedAt
        }
    }

    @discardableResult
    static func submit(
        id: UUID, in store: StudyStore, at now: Date = .now,
        latestInput: WritingInput? = nil, editedAt: Date? = nil, monotonicExpired: Bool = false
    ) throws -> WritingAttempt {
        if let original = store.state.writing.attempts.first(where: { $0.id == id }) { return original }
        guard var draft = store.state.writing.drafts.first(where: { $0.id == id }) else { throw WritingIssue.missing }
        if let latestInput, let editedAt,
           (draft.changedAt ... max(draft.changedAt, now)).contains(editedAt),
           draft.deadline.map({ editedAt <= $0 }) ?? true {
            guard latestInput.isValid else { throw WritingIssue.tooLong }
            draft.input = latestInput
            draft.changedAt = editedAt
        }
        let finish: WritingFinish
        if draft.deadline != nil && now < draft.changedAt {
            finish = .clockChanged
        } else if let deadline = draft.deadline, (now >= deadline || monotonicExpired) {
            finish = .expired
        } else {
            guard draft.input.hasEssay else { throw WritingIssue.empty }
            finish = .submitted
        }
        let submittedAt = min(max(now, draft.changedAt), draft.deadline ?? .distantFuture)
        let attempt = WritingAttempt(
            id: draft.id, ownerID: draft.ownerID, task: draft.task, previousID: draft.previousID,
            startedAt: draft.startedAt, submittedAt: submittedAt, finish: finish, input: draft.input
        )
        try store.update { state in
            state.writing.drafts.removeAll { $0.id == id }
            state.writing.attempts.append(attempt)
            state.activity.append(StudyActivity(
                id: id, kind: .writing, title: draft.task.title,
                detail: "\(attempt.isRevision ? "修订稿" : attempt.finish.title) · \(attempt.wordCount) 词",
                date: submittedAt, context: attempt.isRevision ? .review : .test
            ))
        }
        return attempt
    }

    static func submitExpired(in store: StudyStore, at now: Date = .now) throws {
        let expired = store.state.writing.drafts.filter { $0.remaining(at: now) == 0 }
        for draft in expired { try submit(id: draft.id, in: store, at: now) }
    }

    static func saveReview(_ review: WritingSelfReview, id: UUID, in store: StudyStore) throws {
        guard review.isValid else { throw WritingIssue.tooLong }
        guard store.state.writing.attempts.contains(where: { $0.id == id }) else { throw WritingIssue.missing }
        if store.state.writing.reviews[id] != review {
            try store.update { $0.writing.reviews[id] = review }
        }
    }
}
