import CryptoKit
import Foundation

@MainActor
final class SpeakingWorkRegistry {
    static let shared = SpeakingWorkRegistry()

    private var recordingSessions: Set<UUID> = []
    private var activeWork: [UUID: () -> Void] = [:]
    private(set) var activeAssessmentIDs: Set<UUID> = []

    func beginRecording(_ id: UUID) throws {
        guard recordingSessions.isEmpty else { throw SpeakingAudioError.busy }
        recordingSessions.insert(id)
    }

    func endRecording(_ id: UUID) {
        recordingSessions.remove(id)
    }

    @discardableResult
    func register(id: UUID = UUID(), isAssessment: Bool = false, cancel: @escaping () -> Void) -> UUID {
        activeWork[id] = cancel
        if isAssessment { activeAssessmentIDs.insert(id) }
        return id
    }

    func unregister(_ id: UUID) {
        activeWork.removeValue(forKey: id)
        activeAssessmentIDs.remove(id)
    }

    func cancelAll() {
        let cancellations = Array(activeWork.values)
        cancellations.forEach { $0() }
    }

    func cancelAssessments() {
        let cancellations = activeAssessmentIDs.compactMap { activeWork[$0] }
        cancellations.forEach { $0() }
    }

    func quiesceForDataReplacement() throws {
        guard recordingSessions.isEmpty else { throw SpeakingAudioError.busy }
        cancelAll()
    }
}

enum SpeakingPracticeError: LocalizedError {
    case missingAttempt, inputTooLong, emptyTranscript, assessmentAlreadyRunning, unavailableProvider
    case preparationNotFinished, questionNotReady

    var errorDescription: String? {
        switch self {
        case .missingAttempt: "这次回答已不存在。"
        case .inputTooLong: "文本太长。请删减后再保存。"
        case .emptyTranscript: "请先整理并保存这次回答的文字内容。"
        case .assessmentAlreadyRunning: "这次回答已经在等待反馈。"
        case .unavailableProvider: "可在「我的 → AI 接入与控制」启用个人服务。"
        case .preparationNotFinished: "请完成本次一分钟准备，再开始录音。"
        case .questionNotReady: "请先录下本题的回答，再切换下一问。"
        }
    }
}

@MainActor
enum SpeakingUseCases {
    static func saveDraft(
        _ draft: SpeakingDraft, in store: StudyStore,
        cue: SpeakingCue = .learningASkill, context: SpeakingTaskContext? = nil
    ) throws {
        guard draft.notes.utf8.count <= 2_000 else { throw SpeakingPracticeError.inputTooLong }
        try store.update { state in
            state.speaking.setDraft(draft, for: cue, context: context)
            if context?.kind == .part2, context?.entry == .test, let preparation = draft.preparation {
                state.speaking.recordExposure(for: cue, entry: .test, date: preparation.startedAt)
            }
        }
    }

    static func recordCueExposure(
        _ cue: SpeakingCue, entry: SpeakingEntry, in store: StudyStore, date: Date = .now
    ) throws {
        guard !store.state.speaking.hasExposure(for: cue, entry: entry) else { return }
        try store.update { $0.speaking.recordExposure(for: cue, entry: entry, date: date) }
    }

    static func beginRecording(
        cue: SpeakingCue, mode: SpeakingMode, previousAttemptID: UUID?, in store: StudyStore,
        context: SpeakingTaskContext? = nil, id: UUID = UUID(), date: Date = .now
    ) throws -> SpeakingRecordingSession {
        guard store.state.speaking.pendingRecording == nil else { throw SpeakingAudioError.invalidRecordingState }
        let draft = store.state.speaking.draft(for: cue, context: context)
        if context?.entry == .test, context?.kind == .part2,
           draft.preparation?.secondsRemaining(at: date) != 0 {
            throw SpeakingPracticeError.preparationNotFinished
        }
        let isQuestionSet = context?.kind.isQuestionSet == true
        let recordingMode = context?.mode ?? mode
        let session = SpeakingRecordingSession(
            id: id, profileID: store.state.profile.id, cue: cue, mode: recordingMode,
            previousAttemptID: previousAttemptID, startedAt: date, interruption: nil, context: context,
            questionMarkers: isQuestionSet ? [SpeakingQuestionMarker(index: 0, offset: 0)] : nil,
            preparationNotes: context == nil || draft.notes.isEmpty ? nil : draft.notes
        )
        try store.update { state in
            state.speaking.pendingRecording = session
            state.speaking.recordExposure(for: cue, entry: context?.entry ?? .practice, date: date)
        }
        return session
    }

    static func advanceQuestion(sessionID: UUID, elapsed: TimeInterval, in store: StudyStore) throws {
        guard var session = store.state.speaking.pendingRecording, session.id == sessionID,
              session.context?.kind.isQuestionSet == true, let question = session.questionMarkers?.last,
              question.index + 1 < session.cue.points.count else { return }
        guard (question.offset + 1 ..< session.recordingLimit).contains(elapsed) else {
            throw SpeakingPracticeError.questionNotReady
        }
        session.questionMarkers?.append(SpeakingQuestionMarker(index: question.index + 1, offset: elapsed))
        try store.update { $0.speaking.pendingRecording = session }
    }

    static func finalizeRecording(
        _ id: UUID, interruption: RecordingInterruption?, in store: StudyStore, date: Date = .now
    ) throws -> SpeakingAttempt {
        if let saved = store.state.speaking.attempts.first(where: { $0.id == id }) {
            return saved
        }
        guard var session = store.state.speaking.pendingRecording,
              session.id == id, session.profileID == store.state.profile.id else {
            throw SpeakingAudioError.mismatchedRecording
        }
        if let interruption, session.interruption == nil {
            session.interruption = interruption
            try store.update { $0.speaking.pendingRecording = session }
        }
        let metadata = try SpeakingMediaStore(mediaDirectory: store.mediaDirectory).finalize(session)
        let markers = session.questionMarkers?.map {
            SpeakingQuestionMarker(index: $0.index, offset: min($0.offset, metadata.duration))
        }
        let attempt = SpeakingAttempt(
            id: session.id, profileID: session.profileID, cue: session.cue, mode: session.mode,
            previousAttemptID: session.previousAttemptID, date: date, duration: metadata.duration,
            sha256: metadata.sha256, interruption: session.interruption, context: session.context,
            questionMarkers: markers, preparationNotes: session.preparationNotes
        )
        try store.update { state in
            state.speaking.attempts.append(attempt)
            state.speaking.pendingRecording = nil
            if session.context != nil {
                state.speaking.setDraft(SpeakingDraft(), for: session.cue, context: session.context)
            } else {
                state.speaking.draft.preparation = nil
            }
            let length = Self.clockText(metadata.duration)
            let detail = "\(attempt.taskKind.title) · \(attempt.summaryLabel) · \(length)"
            let context: StudyActivity.Context
            switch attempt.entry {
            case .learning: context = .learning
            case .test: context = .test
            case .practice: context = .practice
            }
            state.activity.append(StudyActivity(
                id: attempt.id, kind: .speaking, title: attempt.cue.title, detail: detail, date: date, context: context
            ))
        }
        return attempt
    }

    static func discardPendingRecording(in store: StudyStore) throws {
        guard let session = store.state.speaking.pendingRecording else { return }
        try SpeakingMediaStore(mediaDirectory: store.mediaDirectory).discard(session)
        try store.update { $0.speaking.pendingRecording = nil }
    }

    static func saveTranscript(
        _ rawText: String, attemptID: UUID, in store: StudyStore, date: Date = .now
    ) throws {
        try checkAttempt(attemptID, in: store)
        guard !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SpeakingPracticeError.emptyTranscript
        }
        guard rawText.utf8.count <= SpeakingAssessmentInput.maximumTranscriptBytes else {
            throw SpeakingPracticeError.inputTooLong
        }
        let previous = store.state.speaking.transcriptRevisions.last { $0.attemptID == attemptID }
        guard rawText != previous?.text else { return }
        let revision = TranscriptRevision(
            id: UUID(), attemptID: attemptID, parentRevisionID: previous?.id,
            origin: previous == nil ? .manual : .edited, text: rawText, createdAt: date
        )
        try store.update { $0.speaking.transcriptRevisions.append(revision) }
    }

    static func saveSelfReview(_ note: String, attemptID: UUID, in store: StudyStore, date: Date = .now) throws {
        try checkAttempt(attemptID, in: store)
        guard note.utf8.count <= 5_000 else { throw SpeakingPracticeError.inputTooLong }
        try store.update { $0.speaking.selfReviews[attemptID] = SpeakingSelfReview(note: note, savedAt: date) }
    }

    static func scheduleExpression(
        _ tip: SpeakingExpressionTip, for attempt: SpeakingAttempt, in store: StudyStore, date: Date = .now
    ) throws {
        try checkAttempt(attempt.id, in: store)
        try store.update { state in
            try state.learning.saveExpression(
                text: tip.text, note: tip.reviewNote, sourceTitle: attempt.cue.title, sourceActivityID: attempt.id, at: date
            )
            let expression = state.learning.expressions.first {
                $0.sourceActivityID == attempt.id && $0.text.caseInsensitiveCompare(tip.text) == .orderedSame
            }
            if let expression { _ = state.learning.addReview(for: expression, at: date) }
        }
    }

    static func recoverInterruptedAssessments(in store: StudyStore) throws {
        let activeIDs = SpeakingWorkRegistry.shared.activeAssessmentIDs
        guard store.state.speaking.assessments.contains(where: { $0.status == .running && !activeIDs.contains($0.id) }) else {
            return
        }
        try store.update { $0.speaking.recoverInterruptedAssessments(activeIDs: activeIDs) }
    }

    static func beginAssessment(
        for input: SpeakingAssessmentInput, config: PersonalProviderConfiguration, in store: StudyStore, date: Date = .now
    ) throws -> SpeakingAssessmentJob {
        guard store.state.speaking.attempts.contains(where: {
            $0.id == input.attemptID && $0.profileID == store.state.profile.id && $0.cue == input.cue
        }) else { throw SpeakingPracticeError.missingAttempt }
        guard store.state.speaking.transcriptRevisions.contains(where: {
            $0.id == input.transcriptRevisionID && $0.attemptID == input.attemptID && $0.text == input.transcript
        }) else { throw SpeakingPracticeError.emptyTranscript }
        guard !store.state.speaking.assessments.contains(where: {
            $0.id == input.jobID || ($0.attemptID == input.attemptID && $0.status == .running)
        }) else { throw SpeakingPracticeError.assessmentAlreadyRunning }
        let job = SpeakingAssessmentJob(
            id: input.jobID, profileID: store.state.profile.id, attemptID: input.attemptID,
            transcriptRevisionID: input.transcriptRevisionID, providerName: config.name,
            providerModel: config.model, recipient: config.recipient, inputHash: try hashInput(input),
            rubricVersion: SpeakingAssessmentInput.rubricVersion, promptVersion: SpeakingAssessmentInput.promptVersion,
            createdAt: date, status: .running
        )
        try store.update { $0.speaking.assessments.append(job) }
        return job
    }

    static func completeAssessment(
        _ job: SpeakingAssessmentJob, as status: SpeakingAssessmentStatus, in store: StudyStore
    ) throws {
        guard store.state.profile.id == job.profileID,
              let attempt = store.state.speaking.attempts.first(where: {
                  $0.id == job.attemptID && $0.profileID == job.profileID
              }),
              let revision = store.state.speaking.transcriptRevisions.first(where: {
                  $0.id == job.transcriptRevisionID && $0.attemptID == job.attemptID
              }),
              let index = store.state.speaking.assessments.firstIndex(where: {
                  $0.id == job.id && $0.status == .running && $0.inputHash == job.inputHash
              }) else { return }
        let restoredInput = SpeakingAssessmentInput(
            jobID: job.id, attemptID: attempt.id, cue: attempt.cue,
            transcriptRevisionID: revision.id, transcript: revision.text
        )
        guard try hashInput(restoredInput) == job.inputHash else { return }
        try store.update { $0.speaking.assessments[index].status = status }
    }

    static func clockText(_ duration: TimeInterval) -> String {
        let seconds = max(0, Int(duration))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    private static func checkAttempt(_ attemptID: UUID, in store: StudyStore) throws {
        guard store.state.speaking.attempts.contains(where: {
            $0.id == attemptID && $0.profileID == store.state.profile.id
        }) else { throw SpeakingPracticeError.missingAttempt }
    }

    private static func hashInput(_ input: SpeakingAssessmentInput) throws -> String {
        struct Snapshot: Encodable {
            let cue: SpeakingCue
            let transcriptRevisionID: UUID
            let transcript: String
            let promptVersion: Int
            let rubricVersion: Int
        }
        let snapshot = Snapshot(cue: input.cue, transcriptRevisionID: input.transcriptRevisionID,
                                transcript: input.transcript, promptVersion: SpeakingAssessmentInput.promptVersion,
                                rubricVersion: SpeakingAssessmentInput.rubricVersion)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try SHA256.hash(data: encoder.encode(snapshot)).map { String(format: "%02x", $0) }.joined()
    }
}
