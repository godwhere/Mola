import Foundation
import CoreTransferable
import UniformTypeIdentifiers

extension UTType {
    static let molaBackup = UTType(exportedAs: "com.yasimola.backup", conformingTo: .data)
}

struct MolaBackupExport: Transferable, Sendable {
    let url: URL
    let date: Date

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .molaBackup) { export in
            SentTransferredFile(export.url)
        }
    }

    func discard() {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}

struct PreparedBackupRestore: Sendable, Identifiable {
    let id: UUID
    let state: StudyState
    let stagedMedia: URL
    let date: Date
    let mediaBytes: Int64
    let savedRecordings: Int

    var omittedRecordings: Int { state.speaking.recordingOmittedFromBackup.count + state.articles.omittedRecordingIDs.count }

    func discard() {
        try? FileManager.default.removeItem(at: stagedMedia)
    }
}

enum MolaBackupFile {
    private struct MediaEntry: Codable {
        let path: String
        let byteCount: Int64
        let sha256: String
    }

    private struct Manifest: Codable {
        let backupFormatVersion: Int
        let createdAt: Date
        let includesRecordings: Bool
        let state: StudyState
        let media: [MediaEntry]
    }

    private struct ExpectedFile {
        let sha256: String
        let bytes: Int64?
    }

    // Fixed magic, 64-bit big-endian manifest length, UTF-8 JSON, then file bodies in manifest order.
    private static let magic = Data("MOLA-BACKUP\n".utf8)
    private static let manifestLimit = 32 * 1_024 * 1_024
    private static let mediaLimit: Int64 = 1_024 * 1_024 * 1_024

    static func write(
        _ snapshot: StudyState,
        includeRecordings: Bool,
        mediaDirectory: URL,
        date: Date = .now
    ) throws -> MolaBackupExport {
        guard snapshot.resources.pendingImports.isEmpty else { throw ResourceFailure.pendingImport }
        var state = snapshot
        state.managedSync = nil
        state.personalMigration = nil
        state.speaking.prepareBackup(includeAudio: includeRecordings)
        state.articles.prepareBackup(includeAudio: includeRecordings)
        state.resources.lastBackupDate = nil
        let expected = try expectedMedia(for: state)
        var entries: [MediaEntry] = []

        for path in expected.keys.sorted() {
            guard let file = expected[path] else { throw ResourceFailure.invalidBackup }
            let url = try ResourceFiles.safeFile(in: mediaDirectory, relativePath: path)
            let size = try ResourceFiles.existingFileSize(url)
            guard size > 0, file.bytes == nil || file.bytes == size else { throw ResourceFailure.integrity }
            entries.append(MediaEntry(path: path, byteCount: size, sha256: file.sha256))
        }

        _ = try validate(entries, expected: expected)
        let manifest = Manifest(backupFormatVersion: 3, createdAt: date,
                                includesRecordings: includeRecordings, state: state, media: entries)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let index = try encoder.encode(manifest)
        guard index.count <= manifestLimit else { throw ResourceFailure.tooLarge }

        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("MolaExport-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let url = folder.appendingPathComponent("雅思魔啦学习备份.molabackup")
        do {
            let output = try ResourceFiles.makeProtectedFile(at: url)
            defer { try? output.close() }
            var length = UInt64(index.count).bigEndian
            try output.write(contentsOf: magic)
            try output.write(contentsOf: withUnsafeBytes(of: &length) { Data($0) })
            try output.write(contentsOf: index)

            for entry in entries {
                let source = try ResourceFiles.safeFile(in: mediaDirectory, relativePath: entry.path)
                let input = try FileHandle(forReadingFrom: source)
                defer { try? input.close() }
                let hash = try ResourceFiles.transfer(input, byteCount: entry.byteCount, writing: output)
                guard hash == entry.sha256, try input.read(upToCount: 1)?.isEmpty != false else {
                    throw ResourceFailure.integrity
                }
            }
            try output.synchronize()
            return MolaBackupExport(url: url, date: date)
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }

    static func prepareRestore(from selected: URL, beside mediaDirectory: URL) throws -> PreparedBackupRestore {
        let fm = FileManager.default
        let id = UUID()
        let staged = mediaDirectory.deletingLastPathComponent()
            .appendingPathComponent("MediaStaged-\(id)", isDirectory: true)
        do {
            let (manifest, mediaBytes) = try ResourceFiles.withSelection(selected) { source in
                try extract(from: source, to: staged)
            }
            for resource in manifest.state.resources.items {
                try ResourceFiles.verifyInstalled(resource, mediaDirectory: staged)
            }
            let recordings = manifest.state.speaking.requiredMediaPaths
            for attempt in manifest.state.speaking.attempts where recordings.contains(attempt.relativeAudioPath) {
                try Task.checkCancellation()
                _ = try SpeakingMediaStore(mediaDirectory: staged).playbackURL(for: attempt)
            }
            let articleRecordings = manifest.state.articles.requiredMediaPaths
            for recording in manifest.state.articles.recordings where articleRecordings.contains(recording.relativeAudioPath) {
                try Task.checkCancellation()
                _ = try ArticleMediaStore(mediaDirectory: staged).playbackURL(for: recording)
            }
            var restoredState = manifest.state
            restoredState.resources.lastBackupDate = nil
            restoredState.speaking.prepareBackup(includeAudio: manifest.includesRecordings)
            restoredState.articles.prepareBackup(includeAudio: manifest.includesRecordings)
            let recordingCount = manifest.media.filter { $0.path.hasPrefix("Recordings/") || $0.path.hasPrefix("Articles/") }.count
            return PreparedBackupRestore(id: id, state: restoredState, stagedMedia: staged, date: manifest.createdAt,
                                         mediaBytes: mediaBytes, savedRecordings: recordingCount)
        } catch {
            try? fm.removeItem(at: staged)
            throw error
        }
    }

    private static func extract(from file: URL, to staged: URL) throws -> (Manifest, Int64) {
        let size = try ResourceFiles.existingFileSize(file)
        guard size >= Int64(magic.count + 8) else { throw ResourceFailure.invalidBackup }
        guard size <= Int64(magic.count + 8 + manifestLimit) + mediaLimit else { throw ResourceFailure.tooLarge }
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        guard try read(input, count: magic.count) == magic else { throw ResourceFailure.invalidBackup }
        let length = try read(input, count: 8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard length > 0, length <= UInt64(manifestLimit), length <= UInt64(size - Int64(magic.count + 8)) else {
            throw ResourceFailure.invalidBackup
        }
        let json = try read(input, count: Int(length))
        let manifest = try decodeManifest(json)
        let expected = try expectedMedia(for: manifest.state)
        let mediaBytes = try validate(manifest.media, expected: expected)
        guard (manifest.includesRecordings || (manifest.state.speaking.requiredMediaPaths.isEmpty && manifest.state.articles.requiredMediaPaths.isEmpty)),
              size == Int64(magic.count + 8) + Int64(length) + mediaBytes else {
            throw ResourceFailure.invalidBackup
        }

        let files = FileManager.default
        try files.createDirectory(at: staged, withIntermediateDirectories: false)
        try excludeRestoreStagingFromSystemBackup(staged)
        for entry in manifest.media {
            let destination = staged.appendingPathComponent(entry.path)
            try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            let output = try ResourceFiles.makeProtectedFile(at: destination)
            defer { try? output.close() }
            guard try ResourceFiles.transfer(input, byteCount: entry.byteCount, writing: output) == entry.sha256 else {
                throw ResourceFailure.integrity
            }
            try output.synchronize()
        }
        return (manifest, mediaBytes)
    }

    private static func excludeRestoreStagingFromSystemBackup(_ staged: URL) throws {
        var url = staged
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    private static func decodeManifest(_ data: Data) throws -> Manifest {
        struct Header: Decodable { let backupFormatVersion: Int }
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data) else { throw ResourceFailure.invalidBackup }
        guard [1, 2, 3].contains(header.backupFormatVersion) else { throw ResourceFailure.unsupportedBackup }
        do { return try decoder.decode(Manifest.self, from: data) }
        catch { throw ResourceFailure.invalidBackup }
    }

    private static func expectedMedia(for state: StudyState) throws -> [String: ExpectedFile] {
        try state.validateForRestore()
        guard state.managedSync == nil, state.personalMigration == nil, state.resources.pendingImports.isEmpty,
              state.speaking.pendingRecording == nil, state.articles.pendingRecording == nil else {
            throw ResourceFailure.invalidBackup
        }
        var originals: [String: ExpectedFile] = [:]
        var byResource: [UUID: PersonalResource] = [:]
        for resource in state.resources.items {
            try ResourceFiles.validateMetadata(resource, ownerID: state.profile.id)
            guard byResource.updateValue(resource, forKey: resource.id) == nil else { throw ResourceFailure.invalidBackup }
            for file in resource.originals {
                originals[file.mediaPath(resourceID: resource.id)] = ExpectedFile(sha256: file.sha256, bytes: file.byteCount)
            }
        }

        var revisions = Set<UUID>()
        var latest: [UUID: UUID] = [:]
        for revision in state.resources.transcripts {
            guard revisions.insert(revision.id).inserted, let resource = byResource[revision.resourceID],
                  let audio = resource.audio, let original = resource.original,
                  original.sha256 == revision.audioSHA256, revision.parentID == latest[resource.id],
                  revision.text.utf8.count <= ResourceFiles.maxTextBytes,
                  !revision.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !revision.segments.isEmpty
            else { throw ResourceFailure.invalidBackup }
            try ResourceTranscriptRevision.validate(revision.segments, durationMs: audio.durationMs)
            latest[resource.id] = revision.id
        }

        var recordings = Set<UUID>()
        let requiredRecordings = state.speaking.requiredMediaPaths
        for attempt in state.speaking.attempts {
            guard recordings.insert(attempt.id).inserted, attempt.profileID == state.profile.id,
                  attempt.hasValidRecordingMetadata,
                  isSHA256(attempt.sha256)
            else { throw ResourceFailure.invalidBackup }
            if requiredRecordings.contains(attempt.relativeAudioPath) {
                originals[attempt.relativeAudioPath] = ExpectedFile(sha256: attempt.sha256, bytes: nil)
            }
        }
        guard state.speaking.recordingOmittedFromBackup.isSubset(of: recordings) else {
            throw ResourceFailure.invalidBackup
        }
        for recording in state.articles.recordings where state.articles.requiredMediaPaths.contains(recording.relativeAudioPath) {
            originals[recording.relativeAudioPath] = ExpectedFile(sha256: recording.sha256, bytes: nil)
        }
        return originals
    }

    private static func validate(_ entries: [MediaEntry], expected: [String: ExpectedFile]) throws -> Int64 {
        guard entries.count == expected.count else { throw ResourceFailure.invalidBackup }
        var total: Int64 = 0
        var seen = Set<String>()
        for entry in entries {
            guard ResourceFiles.acceptsMediaPath(entry.path), seen.insert(entry.path).inserted,
                  let original = expected[entry.path], original.sha256 == entry.sha256,
                  original.bytes == nil || original.bytes == entry.byteCount,
                  entry.byteCount > 0 else { throw ResourceFailure.invalidBackup }
            guard entry.byteCount <= mediaLimit - total else { throw ResourceFailure.tooLarge }
            total += entry.byteCount
        }
        return total
    }

    private static func read(_ input: FileHandle, count: Int) throws -> Data {
        var data = Data()
        while data.count < count {
            try Task.checkCancellation()
            guard let chunk = try input.read(upToCount: count - data.count), !chunk.isEmpty else {
                throw ResourceFailure.invalidBackup
            }
            data.append(chunk)
        }
        return data
    }

    private static func isSHA256(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48 ... 57).contains($0) || (97 ... 102).contains($0) }
    }
}
