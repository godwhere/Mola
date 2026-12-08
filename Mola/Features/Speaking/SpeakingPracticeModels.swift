import Foundation
import Observation

@MainActor
@Observable
final class SpeakingRecordingModel {
    enum Phase: Equatable {
        case idle, requestingPermission, recording, paused, interrupted, finalizing, saved, failed
    }

    private let store: StudyStore
    private let recorder = SpeakingAudioRecorder()
    @ObservationIgnored private var meterTask: Task<Void, Never>?
    @ObservationIgnored private var recordingID: UUID?

    private(set) var phase: Phase = .idle
    private(set) var samples: [Double] = []
    private(set) var elapsed: TimeInterval = 0
    private(set) var errorMessage: String?
    private(set) var permissionWasDenied = false
    var completedAttemptID: UUID?

    init(store: StudyStore) {
        self.store = store
        recorder.didStop = { [weak self] success in
            self?.finish(interruption: success ? nil : .recordingError)
        }
    }

    var hasPermission: Bool { recorder.hasPermission }
    var isCapturing: Bool { phase == .recording || phase == .paused }
    var activeQuestionIndex: Int { store.state.speaking.pendingRecording?.activeQuestionIndex ?? 0 }
    var questionOffset: TimeInterval { store.state.speaking.pendingRecording?.questionMarkers?.last?.offset ?? 0 }
    var lowInputLevel: Bool {
        phase == .recording && elapsed > 2 && samples.suffix(12).allSatisfy { $0 < 0.18 }
    }

    func start(
        cue: SpeakingCue, mode: SpeakingMode, previousAttemptID: UUID?, context: SpeakingTaskContext? = nil
    ) async {
        guard !isCapturing, phase != .requestingPermission, phase != .finalizing else { return }
        guard store.state.speaking.pendingRecording == nil else {
            errorMessage = SpeakingAudioError.invalidRecordingState.localizedDescription
            return
        }
        permissionWasDenied = false
        errorMessage = nil
        let id = UUID()
        do {
            try SpeakingWorkRegistry.shared.beginRecording(id)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        recordingID = id
        phase = .requestingPermission
        let granted = await recorder.askForPermission()
        guard recordingID == id else { return }
        guard granted else {
            permissionWasDenied = true
            failed(SpeakingAudioError.permissionDenied, id: id)
            return
        }
        do {
            let session = try SpeakingUseCases.beginRecording(
                cue: cue, mode: mode, previousAttemptID: previousAttemptID, in: store, context: context, id: id
            )
            let destination = try SpeakingMediaStore(mediaDirectory: store.mediaDirectory).stagingURL(for: session)
            try recorder.start(url: destination, recordingLimit: session.recordingLimit)
            phase = .recording
            elapsed = 0
            samples = []
            sampleMicrophone()
        } catch {
            failed(error, id: id)
        }
    }

    func nextQuestion() {
        guard phase == .recording, let id = recordingID else { return }
        do {
            try SpeakingUseCases.advanceQuestion(sessionID: id, elapsed: max(elapsed, recorder.elapsed), in: store)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func togglePause() {
        guard let id = recordingID, store.state.speaking.pendingRecording?.mode.canPause == true else { return }
        do {
            switch phase {
            case .recording:
                elapsed = max(elapsed, recorder.elapsed)
                recorder.pause()
                stopMetering()
                phase = .paused
            case .paused:
                try recorder.resume(at: elapsed)
                phase = .recording
                sampleMicrophone()
            default: break
            }
        } catch {
            finish(interruption: .recordingError)
            if phase == .failed { failed(error, id: id) }
        }
    }

    func finish(interruption: RecordingInterruption? = nil) {
        guard isCapturing, let id = recordingID else { return }
        phase = interruption == nil ? .finalizing : .interrupted
        stopMetering()
        recorder.stop()
        saveRecording(id, interruption: interruption)
    }

    func recover() {
        guard !isCapturing, phase != .requestingPermission, let session = store.state.speaking.pendingRecording else { return }
        do {
            try SpeakingWorkRegistry.shared.beginRecording(session.id)
            phase = .finalizing
            saveRecording(session.id, interruption: session.interruption ?? .appRestarted)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func discardPendingRecording() {
        guard !isCapturing, phase != .requestingPermission else { return }
        do {
            try SpeakingUseCases.discardPendingRecording(in: store)
            errorMessage = nil
            phase = .idle
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func leave(interruption: RecordingInterruption) {
        if phase == .requestingPermission, let id = recordingID {
            endSession(id)
            phase = .idle
        } else {
            finish(interruption: interruption)
        }
    }

    private func sampleMicrophone() {
        meterTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard self != nil else { return }
                self?.sample()
                do {
                    try await Task.sleep(for: .milliseconds(140))
                } catch {
                    return
                }
            }
        }
    }

    private func sample() {
        guard phase == .recording else { return }
        elapsed = max(elapsed, recorder.elapsed)
        samples.append(recorder.inputLevel())
        if samples.count > 24 { samples.removeFirst() }
        if let limit = store.state.speaking.pendingRecording?.recordingLimit, elapsed >= limit {
            finish()
        }
    }

    private func stopMetering() {
        meterTask?.cancel()
        meterTask = nil
    }

    private func saveRecording(_ id: UUID, interruption: RecordingInterruption?) {
        do {
            let attempt = try SpeakingUseCases.finalizeRecording(id, interruption: interruption, in: store)
            endSession(id)
            errorMessage = nil
            phase = .saved
            completedAttemptID = attempt.id
        } catch {
            failed(error, id: id)
        }
    }

    private func endSession(_ id: UUID) {
        SpeakingWorkRegistry.shared.endRecording(id)
        if recordingID == id { recordingID = nil }
    }

    private func failed(_ error: any Error, id: UUID) {
        errorMessage = error.localizedDescription
        phase = .failed
        endSession(id)
    }
}

struct SpeakingConsent: Identifiable, Sendable {
    var id: UUID { input.jobID }
    let profileID: UUID
    let bindingID: UUID
    let configuration: PersonalProviderConfiguration
    let input: SpeakingAssessmentInput
    let showResubmissionNotice: Bool
    let showBudgetNotice: Bool
}

@MainActor
@Observable
final class SpeakingAssessmentModel {
    private let store: StudyStore
    private let provider: any SpeakingAssessmentProvider
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var activeJob: SpeakingAssessmentJob?
    @ObservationIgnored private var pendingLocalSave: (SpeakingAssessmentJob, SpeakingAssessmentStatus)?

    private(set) var activeJobID: UUID?
    private(set) var errorMessage: String?
    private(set) var canRetryLocalSave = false

    init(store: StudyStore, provider: any SpeakingAssessmentProvider = ChatCompletionsAssessmentProvider()) {
        self.store = store
        self.provider = provider
    }

    func prepareConsent(attempt: SpeakingAttempt, revision: TranscriptRevision) throws -> SpeakingConsent {
        try SpeakingUseCases.recoverInterruptedAssessments(in: store)
        let profileID = store.state.profile.id
        guard let current = try PersonalProviderKeychain.load(profileID: profileID), current.isEnabled else {
            throw SpeakingPracticeError.unavailableProvider
        }
        guard activeJobID == nil, pendingLocalSave == nil else { throw SpeakingPracticeError.assessmentAlreadyRunning }
        guard attempt.profileID == profileID, revision.attemptID == attempt.id else {
            throw SpeakingPracticeError.missingAttempt
        }
        let input = SpeakingAssessmentInput(
            jobID: UUID(), attemptID: attempt.id, cue: attempt.cue, transcriptRevisionID: revision.id,
            transcript: revision.text
        )
        let lastJob = store.state.speaking.assessments.last { $0.attemptID == attempt.id }
        let showBudgetNotice = current.configuration.monthlyRequestReminder.map {
            Self.requestsThisMonth(in: store) + 1 >= $0
        } ?? false
        return SpeakingConsent(
            profileID: profileID, bindingID: current.bindingID, configuration: current.configuration, input: input,
            showResubmissionNotice: lastJob?.status.needsResubmissionNotice ?? false,
            showBudgetNotice: showBudgetNotice
        )
    }

    func start(_ consent: SpeakingConsent) {
        guard activeJobID == nil, pendingLocalSave == nil else { return }
        errorMessage = nil
        do {
            guard store.state.profile.id == consent.profileID,
                  let credential = try PersonalProviderKeychain.load(profileID: consent.profileID),
                  credential.isEnabled, credential.bindingID == consent.bindingID,
                  credential.configuration == consent.configuration else {
                errorMessage = SpeakingAssessmentFailure.credentialChanged.message
                return
            }
            let job = try SpeakingUseCases.beginAssessment(for: consent.input, config: consent.configuration, in: store)
            activeJob = job
            activeJobID = job.id
            SpeakingWorkRegistry.shared.register(id: job.id, isAssessment: true) { [weak self] in
                self?.cancel()
            }
            let provider = self.provider
            task = Task { @MainActor [weak self] in
                let status: SpeakingAssessmentStatus
                do {
                    try Task.checkCancellation()
                    let report = try await provider.assess(consent.input, credential: credential)
                    try Task.checkCancellation()
                    status = .succeeded(report)
                } catch AssessmentTransportError.outcomeUnknown {
                    status = .outcomeUnknown
                } catch let AssessmentTransportError.failed(reason) {
                    status = .failed(reason)
                } catch is CancellationError {
                    return
                } catch {
                    status = .outcomeUnknown
                }
                self?.save(status, for: job)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func cancel() {
        guard let activeJob else { return }
        clearRunningTask()
        saveLocally(.cancelled, for: activeJob)
    }

    func retryLocalSave() {
        guard let (job, status) = pendingLocalSave else { return }
        saveLocally(status, for: job)
    }

    func recoverPreviousRequests() {
        do {
            try SpeakingUseCases.recoverInterruptedAssessments(in: store)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    static func requestsThisMonth(in store: StudyStore, date: Date = .now) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: store.state.profile.timeZoneID) ?? .current
        return store.state.speaking.assessments.count { calendar.isDate($0.createdAt, equalTo: date, toGranularity: .month) }
    }

    private func save(_ status: SpeakingAssessmentStatus, for job: SpeakingAssessmentJob) {
        guard activeJobID == job.id else { return }
        clearRunningTask()
        saveLocally(status, for: job)
    }

    private func saveLocally(_ status: SpeakingAssessmentStatus, for job: SpeakingAssessmentJob) {
        do {
            try SpeakingUseCases.completeAssessment(job, as: status, in: store)
            pendingLocalSave = nil
            canRetryLocalSave = false
            errorMessage = nil
        } catch {
            pendingLocalSave = (job, status)
            canRetryLocalSave = true
            errorMessage = "暂时无法保存反馈状态。可以重试本机保存。"
        }
    }

    private func clearRunningTask() {
        if let activeJobID { SpeakingWorkRegistry.shared.unregister(activeJobID) }
        activeJobID = nil
        activeJob = nil
        task?.cancel()
        task = nil
    }
}
