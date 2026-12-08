import Foundation

@MainActor
enum VocabularyUseCases {
    static func open(_ group: VocabularyGroup, in store: StudyStore, at now: Date = .now) throws -> UUID {
        if let current = store.state.vocabulary.runs.last(where: { $0.group.id == group.id && $0.completedAt == nil }) {
            return current.id
        }
        guard group.isValid else { throw LearningIssue.unavailable }
        let id = UUID()
        try store.update { state in
            state.vocabulary.runs.append(VocabularyRun(
                id: id, profileID: state.profile.id, group: group, startedAt: now
            ))
        }
        return id
    }

    static func select(_ optionID: String, runID: UUID, in store: StudyStore) throws {
        try edit(runID, in: store) { run in
            guard run.isRecall, let entry = run.currentEntry, run.answers[entry.id] == nil,
                  run.group.entries.contains(where: { $0.id == optionID }) else { throw LearningIssue.unavailable }
            run.selectionID = optionID
        }
    }

    static func check(runID: UUID, in store: StudyStore) throws {
        try edit(runID, in: store) { run in
            guard run.isRecall, let entry = run.currentEntry, let choice = run.selectionID else { throw LearningIssue.unanswered }
            if run.answers[entry.id] == nil { run.answers[entry.id] = choice }
        }
    }

    static func advance(runID: UUID, in store: StudyStore, at now: Date = .now) throws {
        if store.state.vocabulary.runs.contains(where: { $0.id == runID && $0.completedAt != nil }) { return }
        try store.update { state in
            guard let index = state.vocabulary.runs.firstIndex(where: { $0.id == runID }) else {
                throw LearningIssue.unavailable
            }
            var run = state.vocabulary.runs[index]
            if run.isRecall {
                guard let entry = run.currentEntry, run.answers[entry.id] != nil else { throw LearningIssue.unanswered }
            }
            run.selectionID = nil
            run.lastPracticedAt = max(run.lastPracticedAt ?? run.startedAt, now)
            if run.cursor == run.group.entries.count * 2 - 1 {
                let completion = max(now, run.startedAt)
                run.completedAt = completion
                state.activity.append(StudyActivity(
                    id: runID, kind: .vocabulary, title: run.group.title,
                    detail: "学习 \(run.group.entries.count) 个表达 · 回忆对 \(run.correct) 个",
                    date: completion, context: .learning
                ))
                for entry in run.group.entries where run.answers[entry.id] != entry.id {
                    try queue(entry, in: &state, source: run, at: completion)
                }
            } else {
                run.cursor += 1
            }
            state.vocabulary.runs[index] = run
        }
    }

    private static func queue(_ entry: VocabularyEntry, in state: inout StudyState, source: VocabularyRun, at date: Date) throws {
        let id: UUID
        if let existing = state.learning.expressions.first(where: { $0.text == entry.text && $0.sourceTitle == source.group.source }) {
            id = existing.id
        } else {
            id = UUID()
            try state.learning.saveExpression(
                text: entry.text, note: "\(entry.meaning)\n\(entry.example)", sourceTitle: source.group.source,
                sourceActivityID: source.id, id: id, at: date
            )
        }
        if let expression = state.learning.expressions.first(where: { $0.id == id }) {
            _ = state.learning.addReview(for: expression, at: date)
        }
    }

    private static func edit(_ id: UUID, in store: StudyStore, _ change: (inout VocabularyRun) throws -> Void) throws {
        try store.update { state in
            guard let index = state.vocabulary.runs.firstIndex(where: { $0.id == id && $0.completedAt == nil }) else {
                throw LearningIssue.unavailable
            }
            try change(&state.vocabulary.runs[index])
            let run = state.vocabulary.runs[index]
            state.vocabulary.runs[index].lastPracticedAt = max(run.lastPracticedAt ?? run.startedAt, .now)
        }
    }
}
