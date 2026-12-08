import CryptoKit
import Foundation

struct VocabularyRemoteArtifact: Decodable, Sendable {
    let bytes: Int
    let sha256: String

    func isValid(maximumBytes: Int) -> Bool {
        (1...maximumBytes).contains(bytes) && sha256.utf8.count == 64 &&
        sha256.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    func matches(_ data: Data) -> Bool {
        guard data.count == bytes else { return false }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == sha256
    }
}

struct VocabularyRemoteIndex: Decodable, Sendable {
    struct Clip: Decodable, Sendable {
        let artifact: VocabularyRemoteArtifact
        let packID: String
        let offset: Int

        private enum CodingKeys: String, CodingKey { case packID, offset }

        init(from decoder: Decoder) throws {
            artifact = try VocabularyRemoteArtifact(from: decoder)
            let values = try decoder.container(keyedBy: CodingKeys.self)
            packID = try values.decode(String.self, forKey: .packID)
            offset = try values.decode(Int.self, forKey: .offset)
        }
    }

    let schemaVersion: Int
    let version: String
    let contentVersion: String
    let clips: [String: Clip]
    let packs: [String: VocabularyRemoteArtifact]
    let books: [String: [String]]

    static func bundled(in bundle: Bundle = .main, pilot: Bool = false) throws -> Self {
        let name = pilot ? "VocabularyRemotePilot" : "VocabularyRemoteIndex"
        guard let url = bundle.url(forResource: name, withExtension: "json") else {
            throw VocabularyRemoteIssue.invalidIndex
        }
        return try load(Data(contentsOf: url))
    }

    static func load(_ data: Data) throws -> Self {
        let index = try JSONDecoder().decode(Self.self, from: data)
        guard index.schemaVersion == 1, isSlug(index.version), !index.contentVersion.isEmpty,
              !index.clips.isEmpty, !index.packs.isEmpty, !index.books.isEmpty,
              index.packs.allSatisfy({ isSlug($0.key) && $0.value.isValid(maximumBytes: 32_000_000) }),
              Set(index.books.values.flatMap { $0 }) == Set(index.packs.keys),
              index.books.allSatisfy({ isSlug($0.key) && !$0.value.isEmpty && Set($0.value).count == $0.value.count }),
              index.clips.allSatisfy({ name, clip in
                  guard name.hasPrefix("vocab-"), name.hasSuffix(".m4a"),
                        isSlug(String(name.dropLast(4))),
                        let pack = index.packs[clip.packID],
                        clip.artifact.isValid(maximumBytes: 4_000_000) else { return false }
                  return clip.offset >= 30 && clip.offset <= pack.bytes - clip.artifact.bytes
              }) else { throw VocabularyRemoteIssue.invalidIndex }
        return index
    }

    private static func isSlug(_ name: String) -> Bool {
        (1...180).contains(name.utf8.count) &&
        name.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) || $0 == 45 }
    }

    static func clipObject(_ name: String) -> String { "clips/\(name)" }
    static func packObject(_ id: String) -> String { "packs/\(id).zip" }
}

enum VocabularyRemoteIssue: LocalizedError {
    case invalidIndex, invalidLink, invalidFile, unavailable, signInRequired, diskSpace, network
    case accessRequired, invalidAccessCode, accessStorage

    var errorDescription: String? {
        switch self {
        case .invalidIndex: "发音下载清单与当前词库不匹配。"
        case .invalidLink, .unavailable: "发音下载服务暂时不可用，请稍后重试。"
        case .invalidFile: "下载的音频未通过校验，请重试。"
        case .signInRequired: "请先在「我的 → 账号与云服务」登录，再下载发音。"
        case .accessRequired: "请在「单词学习设置 → 下载授权」设置有效的授权码。"
        case .invalidAccessCode: "授权码格式有误，请检查后重试。"
        case .accessStorage: "暂时无法读取或保存下载授权，请解锁设备后重试。"
        case .diskSpace: "手机空间不足，请清理空间后继续下载。"
        case .network: "发音尚未缓存。请连接网络后重试。"
        }
    }

    static func message(for error: Error) -> String {
        if let issue = error as? VocabularyRemoteIssue { return issue.localizedDescription }
        if let error = error as? URLError {
            if [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .timedOut].contains(error.code) {
                return network.localizedDescription
            }
        }
        if let error = error as? ManagedError {
            if error.status == 401 || error.status == 403 { return signInRequired.localizedDescription }
            if error.code == "NETWORK" { return network.localizedDescription }
        }
        if (error as NSError).code == NSFileWriteOutOfSpaceError &&
            (error as NSError).domain == NSCocoaErrorDomain { return diskSpace.localizedDescription }
        return unavailable.localizedDescription
    }
}

struct VocabularyRemoteFiles: Sendable {
    let cache: URL
    let offline: URL
    let cacheLimit: Int

    init(cache: URL, offline: URL, cacheLimit: Int = 100_000_000) {
        self.cache = cache
        self.offline = offline
        self.cacheLimit = cacheLimit
    }

    func hasPack(_ artifact: VocabularyRemoteArtifact) -> Bool {
        (try? packURL(artifact).resourceValues(forKeys: [.fileSizeKey]).fileSize) == artifact.bytes
    }

    func localAudio(_ clip: VocabularyRemoteIndex.Clip, in pack: VocabularyRemoteArtifact) throws -> Data? {
        if hasPack(pack) {
            if let bytes = try? readClip(clip, from: pack), clip.artifact.matches(bytes) { return bytes }
            try removePack(pack)
        }
        let url = cacheURL(clip.artifact)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        if let data = try? readVerified(url, artifact: clip.artifact) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            return data
        }
        try? FileManager.default.removeItem(at: url)
        return nil
    }

    func cacheAudio(at url: URL, artifact: VocabularyRemoteArtifact) throws -> Data {
        let bytes = try readVerified(url, artifact: artifact)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try bytes.write(to: cacheURL(artifact), options: .atomic)
        trimCache()
        return bytes
    }

    func stagePack(at url: URL, artifact: VocabularyRemoteArtifact) throws -> URL {
        _ = try readVerified(url, artifact: artifact)
        let stage = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.moveItem(at: url, to: stage)
        return stage
    }

    func installPack(staged url: URL, artifact: VocabularyRemoteArtifact) throws {
        try FileManager.default.createDirectory(at: offline, withIntermediateDirectories: true)
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var root = offline
        try root.setResourceValues(excluded)
        try removePack(artifact)
        try FileManager.default.moveItem(at: url, to: packURL(artifact))
    }

    func removePack(_ artifact: VocabularyRemoteArtifact) throws {
        let url = packURL(artifact)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    private func packURL(_ artifact: VocabularyRemoteArtifact) -> URL {
        offline.appending(path: "\(artifact.sha256).zip")
    }

    private func cacheURL(_ artifact: VocabularyRemoteArtifact) -> URL {
        cache.appending(path: "\(artifact.sha256).m4a")
    }

    private func readClip(_ clip: VocabularyRemoteIndex.Clip, from pack: VocabularyRemoteArtifact) throws -> Data {
        let file = try FileHandle(forReadingFrom: packURL(pack))
        defer { try? file.close() }
        try file.seek(toOffset: UInt64(clip.offset))
        return try file.read(upToCount: clip.artifact.bytes) ?? Data()
    }

    private func readVerified(_ url: URL, artifact: VocabularyRemoteArtifact) throws -> Data {
        guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == artifact.bytes else {
            throw VocabularyRemoteIssue.invalidFile
        }
        let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
        guard artifact.matches(bytes) else { throw VocabularyRemoteIssue.invalidFile }
        return bytes
    }

    private func trimCache() {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: cache, includingPropertiesForKeys: Array(keys))
        else { return }
        let entries = files.compactMap { file -> (URL, Int, Date)? in
            guard let values = try? file.resourceValues(forKeys: keys), let size = values.fileSize else { return nil }
            return (file, size, values.contentModificationDate ?? .distantPast)
        }
        var remaining = entries.reduce(0) { $0 + $1.1 }
        guard remaining > cacheLimit else { return }
        for (url, size, _) in entries.sorted(by: { $0.2 < $1.2 }) {
            if (try? FileManager.default.removeItem(at: url)) != nil { remaining -= size }
            if remaining <= cacheLimit { break }
        }
    }
}
