import AVFoundation
import Foundation
import Observation
import UIKit

enum VocabularyAudioKind: String, Codable, CaseIterable, Sendable {
    case word, example
    var label: String { self == .word ? "单词" : "例句" }
}

struct VocabularyAudioKey: Hashable, Sendable {
    let entryID: String
    let usageID: String
    let accent: VocabularyAccent
    let kind: VocabularyAudioKind

    var fileName: String { "vocab-\(entryID)-\(usageID)-\(accent.rawValue)-\(kind.rawValue).m4a" }
}

struct VocabularyAudioRequest: Equatable, Sendable {
    let key: VocabularyAudioKey
    let text: String
    let ipa: String

    static func make(
        entry: VocabularyEntry, usageID: String, accent: VocabularyAccent, kind: VocabularyAudioKind,
        displayedText: String? = nil
    ) throws -> Self {
        let detail: VocabularyLexicalDetail
        let expectedText: String
        if let snapshot = entry.lexical {
            detail = snapshot
            guard let usage = snapshot.usages.first(where: { $0.id == usageID }) else { throw VocabularyAudioIssue.missingUsage }
            expectedText = kind == .word ? entry.text : usage.example
        } else {
            // Older saved word groups have no pronunciation metadata. Only map them
            // to the current entry when its displayed word, sense and sentence agree.
            guard let current = VocabularyCatalog.entry(id: entry.id),
                  current.text == entry.text, current.meaning == entry.meaning,
                  let currentDetail = current.lexical,
                  let usage = currentDetail.usages.first(where: { $0.id == usageID }) else {
                throw VocabularyAudioIssue.contentChanged
            }
            if kind == .example, usage.example != entry.example { throw VocabularyAudioIssue.contentChanged }
            detail = currentDetail
            expectedText = kind == .word ? entry.text : entry.example
        }
        guard let pronunciation = detail.pronunciation(accent: accent, usageID: usageID) else {
            throw VocabularyAudioIssue.missingUsage
        }
        if let displayedText, displayedText != expectedText { throw VocabularyAudioIssue.contentChanged }
        return Self(key: VocabularyAudioKey(entryID: entry.id, usageID: usageID, accent: accent, kind: kind),
                    text: expectedText, ipa: pronunciation.ipa)
    }
}

struct VocabularyAudioClip: Codable, Sendable {
    let entryID: String
    let usageID: String
    let accent: VocabularyAccent
    let kind: VocabularyAudioKind
    let text: String
    let ipa: String
    let fileName: String
    let voiceID: String
    let durationSeconds: Double

    var key: VocabularyAudioKey { VocabularyAudioKey(entryID: entryID, usageID: usageID, accent: accent, kind: kind) }
}

struct VocabularyAudioManifest: Codable, Sendable {
    let schemaVersion: Int
    let contentVersion: String
    let generator: String
    let clips: [VocabularyAudioClip]
}

struct VocabularyAudioLibrary: Sendable {
    let manifest: VocabularyAudioManifest
    private let clips: [VocabularyAudioKey: VocabularyAudioClip]
    private let resource: @Sendable (String) -> URL?
    private static let mainBundle = Result { try loadBundled(in: .main) }

    init(manifestData: Data, resource: @escaping @Sendable (String) -> URL?) throws {
        let manifest: VocabularyAudioManifest
        do { manifest = try JSONDecoder().decode(VocabularyAudioManifest.self, from: manifestData) }
        catch { throw VocabularyAudioIssue.invalidManifest }
        guard manifest.schemaVersion == 1, !manifest.contentVersion.isEmpty, manifest.generator == "Kokoro v1.0",
              !manifest.clips.isEmpty, Set(manifest.clips.map(\.key)).count == manifest.clips.count,
              Set(manifest.clips.map(\.fileName)).count == manifest.clips.count,
              manifest.clips.allSatisfy({ clip in
                  !clip.entryID.isEmpty && !clip.usageID.isEmpty && !clip.text.isEmpty && !clip.ipa.isEmpty &&
                  !clip.voiceID.isEmpty && clip.fileName == clip.key.fileName &&
                  !clip.fileName.contains("/") && !clip.fileName.contains("\\") &&
                  clip.durationSeconds.isFinite && (0.05...120).contains(clip.durationSeconds)
              }) else { throw VocabularyAudioIssue.invalidManifest }
        self.manifest = manifest
        clips = Dictionary(uniqueKeysWithValues: manifest.clips.map { ($0.key, $0) })
        self.resource = resource
    }

    static func bundled(in bundle: Bundle = .main) throws -> Self {
        if bundle.bundleURL == Bundle.main.bundleURL { return try mainBundle.get() }
        return try loadBundled(in: bundle)
    }

    private static func loadBundled(in bundle: Bundle) throws -> Self {
        guard let url = bundledURL(fileName: "VocabularyAudioManifest.json", in: bundle) else {
            throw VocabularyAudioIssue.missingManifest
        }
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch { throw VocabularyAudioIssue.invalidManifest }
        return try Self(manifestData: data, resource: { bundledURL(fileName: $0, in: bundle) })
    }

    func clip(for request: VocabularyAudioRequest) throws -> VocabularyAudioClip {
        guard let clip = clips[request.key] else { throw VocabularyAudioIssue.missingClip }
        guard clip.text.precomposedStringWithCanonicalMapping == request.text.precomposedStringWithCanonicalMapping,
              clip.ipa.precomposedStringWithCanonicalMapping == request.ipa.precomposedStringWithCanonicalMapping else {
            throw VocabularyAudioIssue.contentChanged
        }
        return clip
    }

    func resource(for request: VocabularyAudioRequest) throws -> (clip: VocabularyAudioClip, url: URL) {
        let clip = try clip(for: request)
        guard let url = resource(clip.fileName), url.isFileURL,
              FileManager.default.fileExists(atPath: url.path) else { throw VocabularyAudioIssue.missingClip }
        return (clip, url)
    }

    private static func bundledURL(fileName: String, in bundle: Bundle) -> URL? {
        let path = fileName as NSString
        let name = path.deletingPathExtension
        let ext = path.pathExtension
        return bundle.url(forResource: name, withExtension: ext, subdirectory: "Resources/VocabularyAudio")
            ?? bundle.url(forResource: name, withExtension: ext, subdirectory: "VocabularyAudio")
            ?? bundle.url(forResource: name, withExtension: ext)
    }
}

enum VocabularyAudioIssue: LocalizedError, Equatable {
    case missingUsage, missingManifest, invalidManifest, missingClip, contentChanged, cannotPlay

    var errorDescription: String? {
        switch self {
        case .missingUsage: "当前用法的音频暂不可用，可以继续查看音标与例句。"
        case .missingManifest, .invalidManifest: "内置单词音频暂不可用，请稍后重试。可以继续静默学习。"
        case .missingClip: "这条用法或口音的音频尚未在本机找到，可以继续静默学习。"
        case .contentChanged: "这条学习记录的文字或音标与现有音频不同，暂不播放，以免读错。"
        case .cannotPlay: "这段音频暂时无法播放，请重试。可以继续静默学习。"
        }
    }
}

@MainActor
@Observable
final class VocabularyAudioPlayer: NSObject, AVAudioPlayerDelegate {
    private(set) var playingKey: VocabularyAudioKey?
    private(set) var loadingKey: VocabularyAudioKey?
    private(set) var issue: String?

    @ObservationIgnored private var library: VocabularyAudioLibrary?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var download: Task<Void, Never>?
    @ObservationIgnored private var ownsSession = false

    override convenience init() {
        self.init(library: nil)
    }

    init(library: VocabularyAudioLibrary?) {
        self.library = library
        super.init()
        let notifications = NotificationCenter.default
        notifications.addObserver(self, selector: #selector(audioInterrupted), name: AVAudioSession.interruptionNotification, object: nil)
        notifications.addObserver(self, selector: #selector(audioRouteChanged), name: AVAudioSession.routeChangeNotification, object: nil)
        notifications.addObserver(self, selector: #selector(applicationBackgrounded), name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    func toggle(_ request: VocabularyAudioRequest, remote: VocabularyRemoteDownloads? = nil,
                workspace: ManagedWorkspace? = nil) throws {
        if playingKey == request.key || loadingKey == request.key { stop(); return }
        stop()
        do {
            let loaded = try library ?? VocabularyAudioLibrary.bundled()
            library = loaded
            let clip = try loaded.clip(for: request)
            if let remote, remote.handles(clip, contentVersion: loaded.manifest.contentVersion) {
                playDownloaded(clip, via: remote, workspace: workspace)
                return
            }
            let resource = try loaded.resource(for: request)
            try start(AVAudioPlayer(contentsOf: resource.url), clip: resource.clip)
        } catch {
            stop()
            let failure = (error as? VocabularyAudioIssue) ?? .cannotPlay
            issue = failure.localizedDescription
            throw failure
        }
    }

    private func playDownloaded(_ clip: VocabularyAudioClip, via remote: VocabularyRemoteDownloads,
                                workspace: ManagedWorkspace?) {
        loadingKey = clip.key
        download = Task { [weak self] in
            do {
                let bytes = try await remote.data(for: clip.fileName, using: workspace)
                try Task.checkCancellation()
                guard let self else { return }
                download = nil
                loadingKey = nil
                try start(AVAudioPlayer(data: bytes), clip: clip)
            } catch {
                guard !Task.isCancelled, let self else { return }
                stop()
                if let failure = error as? VocabularyAudioIssue { issue = failure.localizedDescription }
                else { issue = VocabularyRemoteIssue.message(for: error) }
            }
        }
    }

    private func start(_ next: AVAudioPlayer, clip: VocabularyAudioClip) throws {
        guard next.duration.isFinite, next.duration > 0,
              abs(next.duration - clip.durationSeconds) <= 0.35,
              next.prepareToPlay() else { throw VocabularyAudioIssue.cannotPlay }
        next.delegate = self
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio)
        try session.setActive(true)
        ownsSession = true
        player = next
        guard next.play() else { throw VocabularyAudioIssue.cannotPlay }
        playingKey = clip.key
    }

    func stop() {
        download?.cancel()
        download = nil
        loadingKey = nil
        player?.stop()
        player = nil
        playingKey = nil
        issue = nil
        if ownsSession {
            ownsSession = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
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
        if !success { issue = VocabularyAudioIssue.cannotPlay.localizedDescription }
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
