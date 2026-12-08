import AVFoundation
import Foundation
import Observation
import UIKit

struct ArticleNarrationKey: Hashable, Sendable {
    let articleID: String
    let articleVersion: Int
    let paragraphID: String?
    let accent: VocabularyAccent

    var fileName: String { "narration-\(articleID)-v\(articleVersion)-\(accent.rawValue)-\(paragraphID ?? "full").m4a" }
}

struct ArticleNarrationRequest: Equatable, Sendable {
    let key: ArticleNarrationKey
    let text: String

    static func make(article: ArticleContent, paragraphID: String?, accent: VocabularyAccent) throws -> Self {
        let text: String
        if let paragraphID {
            guard let paragraph = article.paragraphs.first(where: { $0.id == paragraphID }) else {
                throw ArticleNarrationIssue.contentChanged
            }
            text = paragraph.text
        } else {
            text = article.paragraphs.map(\.text).joined(separator: "\n\n")
        }
        guard !text.isEmpty else { throw ArticleNarrationIssue.contentChanged }
        return Self(key: ArticleNarrationKey(articleID: article.id, articleVersion: article.version,
                                             paragraphID: paragraphID, accent: accent), text: text)
    }
}

struct ArticleNarrationParagraphTiming: Codable, Sendable {
    let paragraphID: String
    let startSeconds: Double
    let endSeconds: Double
}

struct ArticleNarrationClip: Codable, Sendable {
    let articleID: String
    let articleVersion: Int
    let paragraphID: String?
    let accent: VocabularyAccent
    let text: String
    let voiceID: String
    let fileName: String
    let durationSeconds: Double
    var paragraphs: [ArticleNarrationParagraphTiming]? = nil

    var key: ArticleNarrationKey {
        ArticleNarrationKey(articleID: articleID, articleVersion: articleVersion, paragraphID: paragraphID, accent: accent)
    }
}

struct ArticleNarrationManifest: Codable, Sendable {
    let schemaVersion: Int
    let contentVersion: String
    let generator: String
    let clips: [ArticleNarrationClip]
}

struct ArticleNarrationLibrary {
    let manifest: ArticleNarrationManifest
    private let clips: [ArticleNarrationKey: ArticleNarrationClip]
    private let resource: (String) -> URL?

    init(manifestData: Data, resource: @escaping (String) -> URL?) throws {
        let manifest: ArticleNarrationManifest
        do { manifest = try JSONDecoder().decode(ArticleNarrationManifest.self, from: manifestData) }
        catch { throw ArticleNarrationIssue.invalidManifest }
        guard manifest.schemaVersion == 1, !manifest.contentVersion.isEmpty, !manifest.generator.isEmpty,
              !manifest.clips.isEmpty, Set(manifest.clips.map(\.key)).count == manifest.clips.count,
              Set(manifest.clips.map(\.fileName)).count == manifest.clips.count,
              manifest.clips.allSatisfy({ clip in
                  !clip.articleID.isEmpty && clip.articleVersion > 0 && clip.paragraphID != "" &&
                  !clip.text.isEmpty && !clip.voiceID.isEmpty && clip.fileName == clip.key.fileName &&
                  !clip.fileName.contains("/") && !clip.fileName.contains("\\") &&
                  clip.durationSeconds.isFinite && (0.05...600).contains(clip.durationSeconds) &&
                  (clip.paragraphs ?? []).allSatisfy { timing in
                      !timing.paragraphID.isEmpty && timing.startSeconds.isFinite && timing.endSeconds.isFinite &&
                      timing.startSeconds >= 0 && timing.endSeconds > timing.startSeconds &&
                      timing.endSeconds <= clip.durationSeconds + 0.35
                  }
              }) else { throw ArticleNarrationIssue.invalidManifest }
        self.manifest = manifest
        clips = Dictionary(uniqueKeysWithValues: manifest.clips.map { ($0.key, $0) })
        self.resource = resource
    }

    static func bundled(in bundle: Bundle = .main) throws -> Self {
        guard let url = bundledURL(fileName: "ArticleNarrationManifest.json", in: bundle) else {
            throw ArticleNarrationIssue.missingManifest
        }
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch { throw ArticleNarrationIssue.invalidManifest }
        return try Self(manifestData: data, resource: { bundledURL(fileName: $0, in: bundle) })
    }

    func clip(for request: ArticleNarrationRequest) throws -> ArticleNarrationClip {
        guard let clip = clips[request.key] else {
            if manifest.clips.contains(where: {
                $0.articleID == request.key.articleID && $0.paragraphID == request.key.paragraphID &&
                $0.accent == request.key.accent && $0.articleVersion != request.key.articleVersion
            }) { throw ArticleNarrationIssue.contentChanged }
            throw ArticleNarrationIssue.missingClip
        }
        guard clip.text.precomposedStringWithCanonicalMapping == request.text.precomposedStringWithCanonicalMapping else {
            throw ArticleNarrationIssue.contentChanged
        }
        return clip
    }

    func resource(for request: ArticleNarrationRequest) throws -> (clip: ArticleNarrationClip, url: URL) {
        let clip = try clip(for: request)
        guard let url = resource(clip.fileName), url.isFileURL,
              FileManager.default.fileExists(atPath: url.path) else { throw ArticleNarrationIssue.missingClip }
        return (clip, url)
    }

    private static func bundledURL(fileName: String, in bundle: Bundle) -> URL? {
        let path = fileName as NSString
        return bundle.url(forResource: path.deletingPathExtension, withExtension: path.pathExtension, subdirectory: "Resources/ArticleNarration")
            ?? bundle.url(forResource: path.deletingPathExtension, withExtension: path.pathExtension, subdirectory: "ArticleNarration")
            ?? bundle.url(forResource: path.deletingPathExtension, withExtension: path.pathExtension)
    }
}

enum ArticleNarrationIssue: LocalizedError, Equatable {
    case missingManifest, invalidManifest, missingClip, contentChanged, cannotPlay

    var errorDescription: String? {
        switch self {
        case .missingManifest, .invalidManifest: "内置文章示范暂不可用，可以继续阅读或自行朗读。"
        case .missingClip: "当前范围或口音的示范音频尚未在本机找到，可以继续阅读或自行朗读。"
        case .contentChanged: "这份文章的版本或文字与示范音频不同，暂不播放，以免读错。"
        case .cannotPlay: "这段示范暂时无法播放，请重试。可以继续阅读或自行朗读。"
        }
    }
}

@MainActor
@Observable
final class ArticleNarrationPlayer: NSObject, AVAudioPlayerDelegate {
    enum Phase: String { case idle, playing, paused }
    static let shared = ArticleNarrationPlayer()

    private(set) var phase: Phase = .idle
    private(set) var activeKey: ArticleNarrationKey?
    private(set) var issue: String?
    private(set) var position: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    @ObservationIgnored private var library: ArticleNarrationLibrary?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var progressTask: Task<Void, Never>?
    @ObservationIgnored private var ownsSession = false
    @ObservationIgnored private var workID: UUID?

    var statusValue: String {
        guard let activeKey else { return phase.rawValue }
        return "\(phase.rawValue):\(activeKey.accent.rawValue):\(activeKey.articleID):\(activeKey.paragraphID ?? "full")"
    }

    init(library: ArticleNarrationLibrary? = nil) {
        self.library = library
        super.init()
        let notifications = NotificationCenter.default
        notifications.addObserver(self, selector: #selector(audioInterrupted), name: AVAudioSession.interruptionNotification, object: nil)
        notifications.addObserver(self, selector: #selector(audioRouteChanged), name: AVAudioSession.routeChangeNotification, object: nil)
        notifications.addObserver(self, selector: #selector(applicationBackgrounded), name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    func play(_ request: ArticleNarrationRequest) {
        stop()
        do {
            let loaded = try library ?? ArticleNarrationLibrary.bundled()
            library = loaded
            let resource = try loaded.resource(for: request)
            let next = try AVAudioPlayer(contentsOf: resource.url)
            guard next.duration.isFinite, next.duration > 0,
                  abs(next.duration - resource.clip.durationSeconds) <= 0.35 else { throw ArticleNarrationIssue.cannotPlay }
            next.delegate = self
            player = next
            duration = next.duration
            activeKey = request.key
            workID = SpeakingWorkRegistry.shared.register { [weak self] in self?.stop() }
            try activateAndPlay()
        } catch { show(error) }
    }

    func pauseOrResume() {
        if phase == .playing {
            player?.pause()
            position = player?.currentTime ?? position
            progressTask?.cancel()
            progressTask = nil
            phase = .paused
            releaseSession()
        } else if phase == .paused {
            do { try activateAndPlay() }
            catch { show(error) }
        }
    }

    func stop() {
        progressTask?.cancel()
        progressTask = nil
        player?.stop()
        player = nil
        activeKey = nil
        position = 0
        duration = 0
        phase = .idle
        issue = nil
        if let workID { SpeakingWorkRegistry.shared.unregister(workID) }
        workID = nil
        releaseSession()
    }

    private func activateAndPlay() throws {
        guard let player else { throw ArticleNarrationIssue.cannotPlay }
        issue = nil
        // Keep session changes in the same synchronous MainActor turn as the
        // existing vocabulary/listening/recording players. An asynchronous old
        // deactivation could otherwise release a newer module's shared session.
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio)
        try session.setActive(true)
        ownsSession = true
        if phase == .paused {
            // Restore the paused cursor after reactivating the audio session.
            player.currentTime = position
        } else if !player.prepareToPlay() {
            throw ArticleNarrationIssue.cannotPlay
        }
        guard player.play() else { throw ArticleNarrationIssue.cannotPlay }
        phase = .playing
        position = max(position, player.currentTime)
        progressTask?.cancel()
        progressTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.phase == .playing else { return }
                self.position = max(self.position, self.player?.currentTime ?? 0)
                do { try await Task.sleep(for: .milliseconds(200)) }
                catch { return }
            }
        }
    }

    private func releaseSession() {
        guard ownsSession else { return }
        ownsSession = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func show(_ error: any Error) {
        stop()
        issue = ((error as? ArticleNarrationIssue) ?? .cannotPlay).localizedDescription
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let identity = ObjectIdentifier(player)
        Task { @MainActor [weak self] in self?.finish(identity, success: flag) }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        let identity = ObjectIdentifier(player)
        Task { @MainActor [weak self] in self?.finish(identity, success: false) }
    }

    private func finish(_ identity: ObjectIdentifier, success: Bool) {
        guard let player, ObjectIdentifier(player) == identity else { return }
        stop()
        if !success { issue = ArticleNarrationIssue.cannotPlay.localizedDescription }
    }

    @objc nonisolated private func audioInterrupted(_ notification: Notification) {
        guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
        Task { @MainActor [weak self] in self?.stop() }
    }

    @objc nonisolated private func audioRouteChanged(_ notification: Notification) {
        guard let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
        Task { @MainActor [weak self] in self?.stop() }
    }

    @objc nonisolated private func applicationBackgrounded(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.stop() }
    }
}
