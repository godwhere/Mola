import AVFoundation
import Observation
import Foundation

enum ListeningPlaybackEnd {
    case finished
    case interrupted(ListeningInterruption)
}

@MainActor
@Observable
final class ListeningAudio: NSObject, AVAudioPlayerDelegate {
    private(set) var position: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    private(set) var isPlaying = false
    private(set) var isPaused = false

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var progressTask: Task<Void, Never>?
    @ObservationIgnored private var segment: ListeningSegment?
    @ObservationIgnored private var looping = false
    @ObservationIgnored private var ownsSession = false
    @ObservationIgnored private var completion: ((ListeningPlaybackEnd) -> Void)?

    // Bundled content is immutable; playback progress must not reload its manifest.
    private static let bundledLibrary = Result { try ListeningAudioLibrary.bundled() }

    nonisolated static func sourceURL(_ material: ListeningMaterial) -> URL? {
        try? ListeningAudioLibrary.bundled().resource(for: material).url
    }

    static func currentMaterial(_ material: ListeningMaterial) throws -> ListeningMaterial {
        try bundledLibrary.get().currentMaterial(for: material)
    }

    static func currentSegment(_ segment: ListeningSegment, in material: ListeningMaterial) throws -> ListeningSegment {
        try bundledLibrary.get().currentSegment(segment, in: material)
    }

    static func validatePlayable(_ material: ListeningMaterial) throws {
        let resource = try bundledLibrary.get().resource(for: material)
        let audio = try AVAudioPlayer(contentsOf: resource.url)
        guard audio.duration > 0, abs(audio.duration - resource.clip.durationSeconds) <= 0.04 else {
            throw ListeningAudioIssue.cannotPlay
        }
    }

    func play(
        _ material: ListeningMaterial,
        segment: ListeningSegment? = nil,
        loop: Bool,
        rate: Float,
        willPlay: () throws -> Void,
        completion: ((ListeningPlaybackEnd) -> Void)? = nil
    ) throws {
        stop()
        let library = try Self.bundledLibrary.get()
        let resource = try library.resource(for: material)
        let next = try AVAudioPlayer(contentsOf: resource.url)
        guard next.duration > 0, abs(next.duration - resource.clip.durationSeconds) <= 0.04 else {
            throw ListeningAudioIssue.cannotPlay
        }
        let currentSegment = try segment.map { try library.currentSegment($0, in: material) }
        if let currentSegment, !currentSegment.isValid(for: next.duration) { throw ListeningAudioIssue.invalidRange }
        next.enableRate = true
        next.delegate = self
        next.rate = rate
        next.currentTime = currentSegment?.start ?? 0
        guard next.prepareToPlay() else { throw ListeningAudioIssue.cannotPlay }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio)
        try session.setActive(true)
        ownsSession = true
        do {
            try willPlay()
        } catch {
            stop()
            throw error
        }
        player = next
        self.completion = completion
        guard next.play() else {
            complete(.interrupted(.mediaFailure))
            throw ListeningAudioIssue.cannotPlay
        }
        duration = next.duration
        position = next.currentTime
        self.segment = currentSegment
        looping = loop
        isPlaying = true
        monitor()
    }

    func pause() {
        guard isPlaying else { return }
        player?.pause()
        isPaused = true
        isPlaying = false
        progressTask?.cancel()
    }

    func resume() {
        guard let player, isPaused else { return }
        if player.play() {
            isPaused = false
            isPlaying = true
            monitor()
        } else {
            stop()
        }
    }

    func setRate(_ rate: Float) {
        player?.rate = rate
    }

    func setLooping(_ loop: Bool) {
        looping = loop
    }

    func stop() {
        progressTask?.cancel()
        progressTask = nil
        player?.stop()
        player = nil
        completion = nil
        position = 0
        isPlaying = false
        isPaused = false
        if ownsSession {
            ownsSession = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    func interrupt(_ reason: ListeningInterruption) {
        guard isPlaying || isPaused else { return }
        complete(.interrupted(reason))
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let identity = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            self?.complete(identity, with: flag ? .finished : .interrupted(.mediaFailure))
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        let identity = ObjectIdentifier(player)
        Task { @MainActor [weak self] in self?.complete(identity, with: .interrupted(.mediaFailure)) }
    }

    private func complete(_ identity: ObjectIdentifier, with end: ListeningPlaybackEnd) {
        guard let player, ObjectIdentifier(player) == identity else { return }
        complete(end)
    }

    private func complete(_ end: ListeningPlaybackEnd) {
        let callback = completion
        stop()
        callback?(end)
    }

    private func monitor() {
        progressTask?.cancel()
        progressTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(50)) }
                catch { break }
                guard let self, let player, isPlaying else { break }
                position = player.currentTime
                if let segment, position >= segment.end {
                    if looping {
                        player.currentTime = segment.start
                    } else {
                        complete(.finished)
                        break
                    }
                }
            }
        }
    }

}
