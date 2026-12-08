import Foundation
import Observation

@MainActor
@Observable
final class ArticleRecordingModel {
    enum Phase: Equatable { case idle, requestingPermission, recording, finalizing, saved, failed }
    private let store: StudyStore
    private let recorder = SpeakingAudioRecorder()
    @ObservationIgnored private var meterTask: Task<Void, Never>?
    @ObservationIgnored private var recordingID: UUID?
    private(set) var phase: Phase = .idle
    private(set) var elapsed: TimeInterval = 0
    private(set) var inputLevel: Double = 0
    private(set) var errorMessage: String?
    private(set) var completedRecordingID: UUID?
    var isCapturing: Bool { phase == .recording }
    var isBusy: Bool { phase == .recording || phase == .requestingPermission || phase == .finalizing }

    init(store: StudyStore) {
        self.store = store
        recorder.didStop = { [weak self] success in
            self?.finish(completed: false, interruption: success ? nil : .recordingError)
        }
    }

    func start(article: ArticleContent, paragraphID: String?, previousRecordingID: UUID?) async {
        guard !isBusy else { return }
        guard store.state.articles.pendingRecording == nil else {
            errorMessage = SpeakingAudioError.invalidRecordingState.localizedDescription
            return
        }
        let id = UUID()
        let profileID = store.state.profile.id
        let replacement = store.replacementCount
        do { try SpeakingWorkRegistry.shared.beginRecording(id) }
        catch { errorMessage = error.localizedDescription; return }
        recordingID = id
        SpeakingWorkRegistry.shared.register(id: id) { [weak self] in self?.leave(interruption: .leftPage) }
        phase = .requestingPermission
        errorMessage = nil
        ArticleNarrationPlayer.shared.stop()
        let granted = await recorder.askForPermission()
        guard recordingID == id else { return }
        guard store.state.profile.id == profileID, store.replacementCount == replacement else {
            fail(ArticleError.invalidRecord, id: id)
            return
        }
        guard granted else { fail(SpeakingAudioError.permissionDenied, id: id); return }
        do {
            let session = try ArticleUseCases.beginRecording(article: article, paragraphID: paragraphID,
                                                            previousRecordingID: previousRecordingID, in: store, id: id)
            let destination = try ArticleMediaStore(mediaDirectory: store.mediaDirectory).stagingURL(for: session)
            try recorder.start(url: destination, recordingLimit: session.recordingLimit)
            phase = .recording
            elapsed = 0
            inputLevel = 0
            completedRecordingID = nil
            meterTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    guard let self, self.phase == .recording else { return }
                    self.elapsed = max(self.elapsed, self.recorder.elapsed)
                    self.inputLevel = self.recorder.inputLevel()
                    if self.elapsed >= session.recordingLimit { self.finish(completed: false); return }
                    do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                }
            }
        } catch { fail(error, id: id) }
    }

    func finish(completed: Bool, interruption: ArticleRecordingInterruption? = nil) {
        guard isCapturing, let id = recordingID else { return }
        phase = .finalizing
        elapsed = max(elapsed, recorder.elapsed)
        meterTask?.cancel()
        meterTask = nil
        recorder.stop()
        save(id, completion: completed ? .completed : .incomplete, interruption: interruption)
    }

    func recover() {
        guard !isBusy, let pending = store.state.articles.pendingRecording else { return }
        do {
            try SpeakingWorkRegistry.shared.beginRecording(pending.id)
            recordingID = pending.id
            phase = .finalizing
            save(pending.id, completion: .interrupted, interruption: pending.interruption ?? .appRestarted)
        } catch { errorMessage = error.localizedDescription }
    }

    func discardPendingRecording() {
        guard !isBusy else { return }
        do {
            try ArticleUseCases.discardPendingRecording(in: store)
            errorMessage = nil
            phase = .idle
        } catch { errorMessage = error.localizedDescription }
    }

    func leave(interruption: ArticleRecordingInterruption) {
        if phase == .requestingPermission, let id = recordingID {
            end(id)
            phase = .idle
        } else {
            finish(completed: false, interruption: interruption)
        }
    }

    private func save(_ id: UUID, completion: ArticleRecordingCompletion, interruption: ArticleRecordingInterruption?) {
        do {
            let recording = try ArticleUseCases.finalizeRecording(id, completion: completion, interruption: interruption, in: store)
            end(id)
            phase = .saved
            errorMessage = nil
            completedRecordingID = recording.id
        } catch { fail(error, id: id) }
    }

    private func fail(_ error: any Error, id: UUID) {
        recorder.stop()
        meterTask?.cancel()
        meterTask = nil
        errorMessage = error.localizedDescription
        phase = .failed
        end(id)
    }

    private func end(_ id: UUID) {
        SpeakingWorkRegistry.shared.unregister(id)
        SpeakingWorkRegistry.shared.endRecording(id)
        if recordingID == id { recordingID = nil }
    }
}
