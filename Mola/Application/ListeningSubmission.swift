import Foundation

@MainActor
enum ListeningSubmission {
    static func submit(
        runID: UUID, in store: StudyStore, at now: Date = .now,
        monotonicExpired: Bool = false, allowIncompleteTimedSubmission: Bool = false,
        interruption: ListeningInterruption? = nil
    ) throws {
        if store.state.activity.contains(where: { $0.id == runID }) { return }
        try store.update { state in
            let run = try state.learning.submitListening(
                runID: runID, profileID: state.profile.id, at: now,
                timeExpiredByMonotonicClock: monotonicExpired, allowIncompleteTimedSubmission: allowIncompleteTimedSubmission,
                interruption: interruption
            )
            let correct = state.learning.attempts.filter { $0.runID == runID && $0.correct }.count
            state.activity.append(StudyActivity(
                id: runID, kind: .listening, title: run.material.title,
                detail: detail(run, correct: correct),
                date: run.submittedAt ?? now, context: run.isTest ? .test : .practice
            ))
        }
    }

    static func settle(in store: StudyStore, at now: Date = .now, recoveringInterruptedPlayback: Bool = false) throws {
        let runs = store.state.learning.listeningRuns.filter { $0.submittedAt == nil && $0.mode == .timed }
        for run in runs {
            let lostPlayback = run.isTest && recoveringInterruptedPlayback && run.playbackFinished == false
            if lostPlayback || run.remaining(at: now) == 0 {
                try submit(runID: run.id, in: store, at: now, interruption: lostPlayback ? .leftDuringPlayback : nil)
            }
        }
    }

    private static func detail(_ run: ListeningRun, correct: Int) -> String {
        let score = "答对 \(correct) / \(run.material.questions.count) 题"
        guard run.isTest else { return "\(run.mode.title) · \(score)" }
        if run.interruption != nil || run.clockMovedBackward { return "听力测试 · 已中断" }
        return "\(run.materialPreviouslySeen ? "听力复测" : "听力测试") · \(score)"
    }
}
