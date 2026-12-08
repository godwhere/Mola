import Foundation

struct ListeningAudioTiming: Codable, Equatable, Sendable {
    let id: String
    let text: String
    let start: TimeInterval
    let end: TimeInterval
    let accent: String
    let voiceID: String

    var segment: ListeningSegment { ListeningSegment(id: id, start: start, end: end, text: text) }
}

struct ListeningAudioClip: Codable, Sendable {
    let materialID: String
    let materialVersion: Int
    let audioName: String
    let fileName: String
    let durationSeconds: TimeInterval
    let sha256: String
    let segments: [ListeningAudioTiming]
}

struct ListeningAudioManifest: Codable, Sendable {
    let schemaVersion: Int
    let contentVersion: String
    let generator: String
    let clips: [ListeningAudioClip]
}

/// Resolves both current catalogs and old saved attempts by content identity.
/// Saved timestamps are never used against a regenerated recording.
struct ListeningAudioLibrary: Sendable {
    let manifest: ListeningAudioManifest
    private let clips: [String: ListeningAudioClip]
    private let locate: @Sendable (String) -> URL?
    private static let mainBundle = Result { try loadBundled(in: .main) }

    init(manifestData: Data, resource: @escaping @Sendable (String) -> URL?) throws {
        let decoded: ListeningAudioManifest
        do { decoded = try JSONDecoder().decode(ListeningAudioManifest.self, from: manifestData) }
        catch { throw ListeningAudioIssue.invalidManifest }
        guard decoded.schemaVersion == 1, !decoded.contentVersion.isEmpty, decoded.generator == "Kokoro v1.0",
              !decoded.clips.isEmpty, Set(decoded.clips.map(\.materialID)).count == decoded.clips.count,
              Set(decoded.clips.map(\.fileName)).count == decoded.clips.count,
              decoded.clips.allSatisfy(Self.isValid) else { throw ListeningAudioIssue.invalidManifest }
        manifest = decoded
        clips = Dictionary(uniqueKeysWithValues: decoded.clips.map { ($0.materialID, $0) })
        locate = resource
    }

    static func bundled(in bundle: Bundle = .main) throws -> Self {
        if bundle.bundleURL == Bundle.main.bundleURL { return try mainBundle.get() }
        return try loadBundled(in: bundle)
    }

    private static func loadBundled(in bundle: Bundle) throws -> Self {
        guard let url = bundledURL("ListeningAudioManifest.json", in: bundle) else {
            throw ListeningAudioIssue.missingManifest
        }
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch { throw ListeningAudioIssue.invalidManifest }
        return try Self(manifestData: data, resource: { bundledURL($0, in: bundle) })
    }

    func clip(for material: ListeningMaterial) throws -> ListeningAudioClip {
        guard let clip = clips[material.id] else { throw ListeningAudioIssue.missingClip }
        guard clip.materialVersion == material.version, clip.audioName == material.audioName,
              clip.segments.count == material.segments.count,
              zip(clip.segments, material.segments).allSatisfy({ timing, saved in
                  timing.id == saved.id && Self.sameText(timing.text, saved.text)
              }) else { throw ListeningAudioIssue.contentChanged }
        return clip
    }

    func currentMaterial(for material: ListeningMaterial) throws -> ListeningMaterial {
        let clip = try clip(for: material)
        return ListeningMaterial(id: material.id, version: material.version, title: material.title,
                                 subtitle: material.subtitle, audioName: material.audioName,
                                 duration: clip.durationSeconds, segments: clip.segments.map(\.segment),
                                 questions: material.questions)
    }

    func currentSegment(_ segment: ListeningSegment, in material: ListeningMaterial) throws -> ListeningSegment {
        let clip = try clip(for: material)
        guard let saved = material.segments.first(where: { $0.id == segment.id }),
              Self.sameText(saved.text, segment.text),
              let timing = clip.segments.first(where: { $0.id == segment.id }) else {
            throw ListeningAudioIssue.contentChanged
        }
        return timing.segment
    }

    func resource(for material: ListeningMaterial) throws -> (clip: ListeningAudioClip, url: URL) {
        let clip = try clip(for: material)
        guard let url = locate(clip.fileName), url.isFileURL,
              FileManager.default.fileExists(atPath: url.path) else { throw ListeningAudioIssue.missingClip }
        return (clip, url)
    }

    private static func isValid(_ clip: ListeningAudioClip) -> Bool {
        guard !clip.materialID.isEmpty, clip.materialVersion > 0,
              !clip.audioName.isEmpty, clip.audioName.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }),
              clip.fileName == clip.audioName + ".m4a",
              clip.durationSeconds.isFinite, (0.05...600).contains(clip.durationSeconds),
              clip.sha256.count == 64, clip.sha256.allSatisfy({ $0.isHexDigit }),
              !clip.segments.isEmpty, Set(clip.segments.map(\.id)).count == clip.segments.count else { return false }
        var previousEnd: TimeInterval = 0
        for timing in clip.segments {
            guard !timing.id.isEmpty, !timing.text.isEmpty, timing.segment.isValid(for: clip.durationSeconds),
                  timing.start >= previousEnd,
                  (timing.accent == "british" && timing.voiceID.hasPrefix("b")) ||
                  (timing.accent == "american" && timing.voiceID.hasPrefix("a")) else { return false }
            previousEnd = timing.end
        }
        return true
    }

    private static func sameText(_ first: String, _ second: String) -> Bool {
        first.precomposedStringWithCanonicalMapping == second.precomposedStringWithCanonicalMapping
    }

    private static func bundledURL(_ fileName: String, in bundle: Bundle) -> URL? {
        let path = fileName as NSString
        return bundle.url(forResource: path.deletingPathExtension, withExtension: path.pathExtension, subdirectory: "Assets/SeedAudio")
            ?? bundle.url(forResource: path.deletingPathExtension, withExtension: path.pathExtension, subdirectory: "SeedAudio")
            ?? bundle.url(forResource: path.deletingPathExtension, withExtension: path.pathExtension)
    }
}

enum ListeningAudioIssue: LocalizedError, Equatable {
    case missingManifest, invalidManifest, missingClip, contentChanged, cannotPlay, invalidRange

    var errorDescription: String? {
        switch self {
        case .missingManifest, .invalidManifest: "内置听力音频暂不可用，请稍后重试。"
        case .missingClip: "这段听力音频未在本机找到。"
        case .contentChanged: "这份学习记录的原文与当前音轨不同，暂不播放，以免定位到错误内容。"
        case .cannotPlay: "这段听力音频暂时无法播放，请重试。"
        case .invalidRange: "这条音频时间标记超出了音轨。"
        }
    }
}
