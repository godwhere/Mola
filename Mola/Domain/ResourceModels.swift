import Foundation

struct ResourceState: Codable, Sendable {
    var items: [PersonalResource] = []
    var transcripts: [ResourceTranscriptRevision] = []
    var pendingImports: [PendingResourceImport] = []
    var lastBackupDate: Date?
    // Link records are immutable once synced. The local archive keeps bookmark choices separately.
    var unbookmarkedLinkIDs: Set<UUID>?

    func isBookmarked(_ resource: PersonalResource) -> Bool {
        resource.kind == .link && unbookmarkedLinkIDs?.contains(resource.id) != true
    }
}

enum PersonalResourceKind: String, Codable, Sendable {
    case audio, text, link, studyPackage

    var title: String {
        switch self {
        case .audio: "音频"
        case .text: "原文"
        case .link: "外部链接"
        case .studyPackage: "个人练习包"
        }
    }

    var icon: String {
        switch self {
        case .audio: "headphones"
        case .text: "doc.text"
        case .link: "link"
        case .studyPackage: "book.closed"
        }
    }
}

enum ResourceSourceKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case original, permission, external

    var id: Self { self }

    var title: String {
        switch self {
        case .original: "本人原创"
        case .permission: "已有使用许可"
        case .external: "外部来源"
        }
    }
}

struct ResourceSource: Codable, Equatable, Sendable {
    var kind: ResourceSourceKind = .original
    var author: String = ""
    var address: String = ""
    var evidence: String = ""

    var url: URL? {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: text),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil else {
            return nil
        }
        return parts.url
    }

    func validate(requiresAddress: Bool = false) throws {
        guard author.utf8.count <= 500, address.utf8.count <= 2_000, evidence.utf8.count <= 8_000,
              (!requiresAddress && address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) || url != nil else {
            throw ResourceFailure.invalidSource
        }
    }

    var scopeLabel: String {
        kind == .original ? "个人本机 · 本人原创" : "个人本机 · 其他用途待核验"
    }
}

struct ResourceOriginal: Codable, Equatable, Sendable {
    let filename: String
    let originalName: String
    let byteCount: Int64
    let sha256: String

    static let audioExtensions = ["aac", "aif", "aiff", "caf", "flac", "m4a", "mp3", "wav"]
    static let safeFilenames = Set(audioExtensions.map { "original.\($0)" } + [
        "original.txt", "original.json", "transcript.txt"
    ])

    func mediaPath(resourceID: UUID) -> String {
        "Imports/\(resourceID.uuidString)/\(filename)"
    }

    var hasValidIdentity: Bool {
        Self.safeFilenames.contains(filename) && !originalName.isEmpty && originalName.utf8.count <= 1_024
            && byteCount > 0 && sha256.isSHA256
    }
}

extension String {
    fileprivate var isSHA256: Bool {
        utf8.count == 64 && utf8.allSatisfy { (48 ... 57).contains($0) || (97 ... 102).contains($0) }
    }
}

struct ResourceAudioInfo: Codable, Equatable, Sendable {
    let durationMs: Int64
    let codec: String
    let sampleRate: Double
    let channels: Int
}

struct PersonalResource: Codable, Identifiable, Sendable {
    let id: UUID
    let ownerID: UUID
    let kind: PersonalResourceKind
    let title: String
    let source: ResourceSource
    let transcriptSource: ResourceSource?
    let original: ResourceOriginal?
    let transcriptOriginal: ResourceOriginal?
    let audio: ResourceAudioInfo?
    let package: ResourcePackageIdentity?
    let addedAt: Date

    var originals: [ResourceOriginal] { [original, transcriptOriginal].compactMap { $0 } }
    var byteCount: Int64 { originals.reduce(0) { $0 + $1.byteCount } }
    var version: Int { package?.version ?? 1 }
}

struct PendingResourceImport: Codable, Identifiable, Sendable {
    let resource: PersonalResource
    var id: UUID { resource.id }
}

struct ResourceTimeRange: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let startMs: Int64
    let endMs: Int64
    let text: String

    init(id: UUID = UUID(), startMs: Int64, endMs: Int64, text: String) {
        self.id = id
        self.startMs = startMs
        self.endMs = endMs
        self.text = text
    }
}

struct ResourceTranscriptRevision: Codable, Identifiable, Sendable {
    let id: UUID
    let resourceID: UUID
    let parentID: UUID?
    let audioSHA256: String
    let text: String
    let segments: [ResourceTimeRange]
    let savedAt: Date

    static func validate(_ segments: [ResourceTimeRange], durationMs: Int64) throws {
        var priorEnd: Int64 = 0
        var identifiers = Set<UUID>()
        guard segments.count <= 1_000 else { throw ResourceFailure.invalidTimeRange }
        for segment in segments {
            guard identifiers.insert(segment.id).inserted,
                  segment.startMs >= priorEnd,
                  segment.endMs > segment.startMs,
                  segment.endMs <= durationMs,
                  !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  segment.text.utf8.count <= 4_000 else { throw ResourceFailure.invalidTimeRange }
            priorEnd = segment.endMs
        }
    }
}

struct ResourcePackageIdentity: Codable, Equatable, Sendable {
    let id: String
    let version: Int
    let itemCount: Int
}

struct PersonalContentPackage: Decodable, Sendable {
    struct AssetMarker: Decodable, Sendable {}

    struct Question: Decodable, Identifiable, Sendable {
        struct Option: Decodable, Identifiable, Sendable {
            let id: String
            let text: String
        }

        struct Answer: Decodable, Sendable {
            let ruleVersion: Int
            let optionID: String
        }

        struct Rights: Decodable, Sendable {
            let kind: String
            let holder: String
        }

        let id: String
        let version: Int
        let skill: String
        let examType: String
        let type: String
        let passage: String?
        let prompt: String
        let options: [Option]
        let answer: Answer
        let explanation: String
        let rights: Rights
    }

    struct Lesson: Decodable, Sendable {
        struct Step: Decodable, Sendable {
            let id: String
            let type: String
            let itemID: String
            let itemVersion: Int
        }

        let id: String
        let version: Int
        let steps: [Step]
    }

    let schemaVersion: Int
    let packageID: String
    let version: Int
    let items: [Question]
    let assets: [AssetMarker]
    let lessons: [Lesson]

    var identity: ResourcePackageIdentity {
        ResourcePackageIdentity(id: packageID, version: version, itemCount: items.count)
    }

    static func decode(_ bytes: Data) throws -> Self {
        struct Header: Decodable {
            let schemaVersion: Int
            let sampleOnly: Bool?
        }
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: bytes) else {
            throw ResourceFailure.invalidPackage
        }
        guard header.sampleOnly != true else { throw ResourceFailure.samplePackage }
        guard header.schemaVersion == 1 else { throw ResourceFailure.unsupportedPackage }
        let package: Self
        do { package = try decoder.decode(Self.self, from: bytes) }
        catch { throw ResourceFailure.invalidPackage }
        try package.validate()
        return package
    }

    private func validate() throws {
        guard assets.isEmpty else { throw ResourceFailure.unsupportedPackageAssets }
        guard Self.validIdentifier(packageID), version > 0, (1 ... 100).contains(items.count),
              lessons.count <= 40 else { throw ResourceFailure.invalidPackage }

        var itemVersions: [String: Int] = [:]
        for item in items {
            guard itemVersions[item.id] == nil, Self.validIdentifier(item.id), item.version > 0,
                  item.examType == "academic", ["reading", "listening"].contains(item.skill),
                  item.type == "singleChoice", Self.validText(item.prompt, maximum: 4_000),
                  Self.validText(item.explanation, maximum: 8_000),
                  item.passage.map({ $0.utf8.count <= 20_000 }) ?? true,
                  (2 ... 8).contains(item.options.count), item.answer.ruleVersion > 0,
                  Self.validText(item.rights.kind, maximum: 100), Self.validText(item.rights.holder, maximum: 500)
            else { throw ResourceFailure.invalidPackage }
            var choices = Set<String>()
            for option in item.options {
                guard Self.validIdentifier(option.id), Self.validText(option.text, maximum: 2_000),
                      choices.insert(option.id).inserted else { throw ResourceFailure.invalidPackage }
            }
            guard choices.contains(item.answer.optionID) else { throw ResourceFailure.invalidPackage }
            itemVersions[item.id] = item.version
        }

        var lessonIDs = Set<String>()
        for lesson in lessons {
            guard Self.validIdentifier(lesson.id), lesson.version > 0,
                  lessonIDs.insert(lesson.id).inserted, (1 ... 80).contains(lesson.steps.count)
            else { throw ResourceFailure.invalidPackage }
            var stepIDs = Set<String>()
            for step in lesson.steps {
                guard Self.validIdentifier(step.id), stepIDs.insert(step.id).inserted,
                      ["question", "explanation"].contains(step.type),
                      itemVersions[step.itemID] == step.itemVersion
                else { throw ResourceFailure.invalidPackage }
            }
        }
    }

    private static func validIdentifier(_ value: String) -> Bool {
        (1 ... 120).contains(value.utf8.count) && value.utf8.allSatisfy {
            (48 ... 57).contains($0) || (65 ... 90).contains($0) || (97 ... 122).contains($0)
                || [45, 46, 95].contains($0)
        }
    }

    private static func validText(_ text: String, maximum: Int) -> Bool {
        text.utf8.count <= maximum && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

enum ResourceFailure: LocalizedError, Equatable {
    case invalidSource, unsupportedFile, emptyFile, tooLarge, invalidAudio, invalidText
    case invalidPackage, samplePackage, unsupportedPackage, unsupportedPackageAssets, packageConflict
    case missingMedia, integrity, invalidTimeRange, transcriptConflict, emptyTranscript, profileChanged
    case unsupportedBackup, invalidBackup, pendingImport, pendingRecording, freshBackupRequired

    var errorDescription: String? {
        switch self {
        case .invalidSource: "请检查来源信息。网址须为有效的 HTTP 或 HTTPS 链接。"
        case .unsupportedFile: "请选择支持的音频、UTF-8 文本或个人练习包。"
        case .emptyFile: "所选文件为空。"
        case .tooLarge: "所选文件超过当前导入或备份的容量上限。"
        case .invalidAudio: "无法读取这段音频，请检查文件或另存为常见的音频格式。"
        case .invalidText: "无法读取这份文字，请选用 UTF-8 编码的纯文本。"
        case .invalidPackage: "请检查练习包的格式、题目版本、答案和引用。"
        case .samplePackage: "这是资源合同示例，缺少可用的正式音轨。"
        case .unsupportedPackage: "当前版本支持第 1 版个人练习包。"
        case .unsupportedPackageAssets: "当前支持不附带媒体的个人单选题包。音频可另存为个人原件。"
        case .packageConflict: "已有同 ID、同版本但内容不同的练习包，请提高包版本后再导入。"
        case .missingMedia: "无法找到该原件。请解锁设备，或检查文件是否完整。"
        case .integrity: "文件与记录的大小或校验值不一致。"
        case .invalidTimeRange: "请输入有效且互不重叠的时间段，结束时间须在音轨范围内。"
        case .transcriptConflict: "已保存了另一版转录稿。请刷新后再编辑。"
        case .emptyTranscript: "请输入转录稿，或附上至少一条时间标注。"
        case .profileChanged: "本机档案已更改，请重新开始此次操作。"
        case .unsupportedBackup: "备份版本超出当前应用的支持范围。"
        case .invalidBackup: "备份格式、记录引用或内容校验有误。"
        case .pendingImport: "仍有已确认的资料导入等待完成。请先在资源库处理。"
        case .pendingRecording: "仍有等待恢复的口语录音。请先处理后再恢复备份。"
        case .freshBackupRequired: "本机档案已有更新，请重新导出当前备份后再替换。"
        }
    }
}
