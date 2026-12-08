import AVFoundation
import CryptoKit
import Foundation

struct PreparedResourceFiles: Sendable, Identifiable {
    let id: UUID
    let kind: PersonalResourceKind
    let original: ResourceOriginal
    let transcriptOriginal: ResourceOriginal?
    let audio: ResourceAudioInfo?
    let package: ResourcePackageIdentity?

    var defaultTitle: String {
        (original.originalName as NSString).deletingPathExtension
    }
}

enum ResourceFiles {
    static let maxAudioBytes: Int64 = 100 * 1_024 * 1_024
    static let maxTextBytes: Int64 = 2 * 1_024 * 1_024

    static func stagingRoot(for mediaDirectory: URL) -> URL {
        mediaDirectory.deletingLastPathComponent().appendingPathComponent("ResourceImports", isDirectory: true)
    }

    static func prepare(
        selected: URL,
        additionalTranscript: URL?,
        mediaDirectory: URL,
        id: UUID = UUID()
    ) throws -> PreparedResourceFiles {
        let ext = selected.pathExtension.lowercased()
        let kind: PersonalResourceKind
        switch ext {
        case "txt": kind = .text
        case "json": kind = .studyPackage
        case let value where ResourceOriginal.audioExtensions.contains(value): kind = .audio
        default: throw ResourceFailure.unsupportedFile
        }

        let folder = stagingDirectory(in: mediaDirectory, id: id)
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            let original = try stage(selected, in: folder, filename: "original.\(ext)",
                                     limit: kind == .audio ? maxAudioBytes : maxTextBytes)
            let originalURL = folder.appendingPathComponent(original.filename)
            var audio: ResourceAudioInfo?
            var package: ResourcePackageIdentity?
            var transcript: ResourceOriginal?

            switch kind {
            case .audio:
                audio = try audioInfo(at: originalURL)
                if let additionalTranscript {
                    transcript = try stage(additionalTranscript, in: folder, filename: "transcript.txt",
                                           limit: maxTextBytes)
                    _ = try readText(at: folder.appendingPathComponent("transcript.txt"))
                }
            case .studyPackage:
                package = try readPackage(at: originalURL).identity
            case .text:
                _ = try readText(at: originalURL)
            case .link:
                throw ResourceFailure.unsupportedFile
            }
            try Task.checkCancellation()
            return PreparedResourceFiles(id: id, kind: kind, original: original,
                                         transcriptOriginal: transcript, audio: audio, package: package)
        } catch {
            try? files.removeItem(at: folder)
            throw error
        }
    }

    static func stageTranscript(
        _ selected: URL,
        for prepared: PreparedResourceFiles,
        mediaDirectory: URL
    ) throws -> PreparedResourceFiles {
        guard prepared.kind == .audio else { throw ResourceFailure.unsupportedFile }
        let folder = stagingDirectory(in: mediaDirectory, id: prepared.id)
        let temporary = folder.appendingPathComponent(UUID().uuidString)
        let finalURL = folder.appendingPathComponent("transcript.txt")
        defer { try? FileManager.default.removeItem(at: temporary) }

        let result = try withSelection(selected) {
            try transferFile($0, to: temporary, maximum: maxTextBytes)
        }
        _ = try readText(at: temporary)
        if FileManager.default.fileExists(atPath: finalURL.path) {
            _ = try FileManager.default.replaceItemAt(finalURL, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: finalURL)
        }
        let original = ResourceOriginal(filename: "transcript.txt", originalName: selected.lastPathComponent,
                                        byteCount: result.bytes, sha256: result.hash)
        return PreparedResourceFiles(id: prepared.id, kind: prepared.kind, original: prepared.original,
                                     transcriptOriginal: original, audio: prepared.audio, package: prepared.package)
    }

    static func verifyPending(_ resource: PersonalResource, mediaDirectory: URL) throws {
        let promoted = installedDirectory(in: mediaDirectory, id: resource.id)
        let folder = FileManager.default.fileExists(atPath: promoted.path)
            ? promoted : stagingDirectory(in: mediaDirectory, id: resource.id)
        try verifyFiles(of: resource, in: folder)
    }

    static func promote(_ resource: PersonalResource, mediaDirectory: URL) throws {
        let source = stagingDirectory(in: mediaDirectory, id: resource.id)
        let destination = installedDirectory(in: mediaDirectory, id: resource.id)
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destination.path) { return }
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.moveItem(at: source, to: destination)
    }

    static func discardPrepared(id: UUID, mediaDirectory: URL) {
        let folder = stagingDirectory(in: mediaDirectory, id: id)
        try? FileManager.default.removeItem(at: folder)
    }

    static func removePendingFiles(id: UUID, mediaDirectory: URL) throws {
        let fileManager = FileManager.default
        let paths = [
            stagingDirectory(in: mediaDirectory, id: id),
            installedDirectory(in: mediaDirectory, id: id)
        ]
        for path in paths where fileManager.fileExists(atPath: path.path) {
            try fileManager.removeItem(at: path)
        }
    }

    static func verifyInstalled(_ resource: PersonalResource, mediaDirectory: URL) throws {
        if resource.kind == .link { return }
        try verifyFiles(of: resource, in: installedDirectory(in: mediaDirectory, id: resource.id))
    }

    static func validateMetadata(_ resource: PersonalResource, ownerID: UUID) throws {
        guard resource.ownerID == ownerID,
              !resource.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              resource.title.utf8.count <= 800,
              resource.originals.allSatisfy(\.hasValidIdentity) else { throw ResourceFailure.invalidBackup }
        try resource.source.validate(requiresAddress: resource.kind == .link)

        switch resource.kind {
        case .link:
            guard resource.originals.isEmpty, resource.transcriptSource == nil,
                  resource.audio == nil, resource.package == nil else { throw ResourceFailure.invalidBackup }
        case .text, .studyPackage:
            let expectedName = resource.kind == .text ? "original.txt" : "original.json"
            guard let file = resource.original, file.filename == expectedName, file.byteCount <= maxTextBytes,
                  resource.transcriptOriginal == nil, resource.transcriptSource == nil, resource.audio == nil,
                  (resource.kind == .studyPackage) == (resource.package != nil)
            else { throw ResourceFailure.invalidBackup }
        case .audio:
            guard let file = resource.original,
                  ResourceOriginal.audioExtensions.contains((file.filename as NSString).pathExtension),
                  file.byteCount <= maxAudioBytes, let audio = resource.audio, audio.durationMs > 0,
                  audio.sampleRate.isFinite, audio.sampleRate > 0, audio.channels > 0,
                  resource.package == nil else { throw ResourceFailure.invalidBackup }
            if let transcript = resource.transcriptOriginal {
                guard transcript.filename == "transcript.txt", transcript.byteCount <= maxTextBytes,
                      let source = resource.transcriptSource else { throw ResourceFailure.invalidBackup }
                try source.validate()
            } else if resource.transcriptSource != nil {
                throw ResourceFailure.invalidBackup
            }
        }
    }

    static func originalURL(_ original: ResourceOriginal, in resource: PersonalResource, mediaDirectory: URL) throws -> URL {
        try safeFile(in: mediaDirectory, relativePath: original.mediaPath(resourceID: resource.id))
    }

    static func text(for resource: PersonalResource, mediaDirectory: URL, transcript: Bool = false) throws -> String {
        guard let original = transcript ? resource.transcriptOriginal : resource.original else {
            throw ResourceFailure.missingMedia
        }
        let file = try originalURL(original, in: resource, mediaDirectory: mediaDirectory)
        return try readText(at: file)
    }

    static func package(for resource: PersonalResource, mediaDirectory: URL) throws -> PersonalContentPackage {
        guard let original = resource.original else { throw ResourceFailure.missingMedia }
        let file = try originalURL(original, in: resource, mediaDirectory: mediaDirectory)
        return try readPackage(at: file)
    }

    static func safeFile(in root: URL, relativePath: String) throws -> URL {
        guard acceptsMediaPath(relativePath) else { throw ResourceFailure.integrity }
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        var url = root
        for (index, name) in parts.enumerated() {
            url.appendPathComponent(String(name))
            let isLast = index == parts.count - 1
            let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey]
            let values = try url.resourceValues(forKeys: keys)
            guard values.isSymbolicLink == false, (isLast ? values.isRegularFile : values.isDirectory) == true
            else { throw ResourceFailure.missingMedia }
        }
        return url
    }

    static func acceptsMediaPath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 3, parts[0] == "Imports" {
            return UUID(uuidString: parts[1])?.uuidString == parts[1]
                && ResourceOriginal.safeFilenames.contains(parts[2])
        }
        if parts.count == 2, parts[0] == "Recordings", parts[1].hasSuffix(".m4a") {
            let identifier = String(parts[1].dropLast(4))
            return UUID(uuidString: identifier)?.uuidString == identifier
        }
        if parts.count == 2, parts[0] == "Articles", parts[1].hasSuffix(".m4a") {
            let identifier = String(parts[1].dropLast(4))
            return UUID(uuidString: identifier)?.uuidString.lowercased() == identifier
        }
        return false
    }

    static func storageBytes(at folder: URL) throws -> Int64 {
        guard FileManager.default.fileExists(atPath: folder.path) else { return 0 }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        var iterationError: Error?
        guard let contents = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles,
            errorHandler: { _, error in iterationError = error; return false }
        ) else { throw ResourceFailure.missingMedia }
        var sum: Int64 = 0
        for case let file as URL in contents {
            let values = try file.resourceValues(forKeys: keys)
            if values.isRegularFile == true && values.isSymbolicLink == false, let bytes = values.fileSize {
                sum += Int64(bytes)
            }
        }
        if let iterationError { throw iterationError }
        return sum
    }

    static func withSelection<Result>(_ url: URL, perform: (URL) throws -> Result) rethrows -> Result {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try perform(url)
    }

    static func existingFileSize(_ file: URL) throws -> Int64 {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink == false, let size = values.fileSize else {
            throw ResourceFailure.unsupportedFile
        }
        return Int64(size)
    }

    static func makeProtectedFile(at url: URL) throws -> FileHandle {
        let created = FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [
            .protectionKey: FileProtectionType.complete
        ])
        guard created else { throw CocoaError(.fileWriteUnknown) }
        return try FileHandle(forWritingTo: url)
    }

    static func transfer(_ input: FileHandle, byteCount: Int64, writing output: FileHandle?) throws -> String {
        var remaining = byteCount
        var hash = SHA256()
        while remaining > 0 {
            try Task.checkCancellation()
            let count = Int(min(remaining, 128 * 1_024))
            guard let bytes = try input.read(upToCount: count), !bytes.isEmpty else {
                throw ResourceFailure.integrity
            }
            hash.update(data: bytes)
            try output?.write(contentsOf: bytes)
            remaining -= Int64(bytes.count)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func stage(_ selected: URL, in folder: URL, filename: String, limit: Int64) throws -> ResourceOriginal {
        let destination = folder.appendingPathComponent(filename)
        let result = try withSelection(selected) { try transferFile($0, to: destination, maximum: limit) }
        return ResourceOriginal(filename: filename, originalName: selected.lastPathComponent,
                                byteCount: result.bytes, sha256: result.hash)
    }

    private static func transferFile(_ source: URL, to destination: URL, maximum: Int64) throws -> (bytes: Int64, hash: String) {
        let size = try existingFileSize(source)
        guard size > 0 else { throw ResourceFailure.emptyFile }
        guard size <= maximum else { throw ResourceFailure.tooLarge }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try makeProtectedFile(at: destination)
        defer { try? output.close() }
        let hash = try transfer(input, byteCount: size, writing: output)
        guard try input.read(upToCount: 1)?.isEmpty != false else { throw ResourceFailure.integrity }
        try output.synchronize()
        return (size, hash)
    }

    private static func stagingDirectory(in mediaDirectory: URL, id: UUID) -> URL {
        stagingRoot(for: mediaDirectory).appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private static func installedDirectory(in mediaDirectory: URL, id: UUID) -> URL {
        mediaDirectory.appendingPathComponent("Imports", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private static func verifyFiles(of resource: PersonalResource, in folder: URL) throws {
        let folderValues = try folder.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard folderValues.isSymbolicLink == false, folderValues.isDirectory == true else {
            throw ResourceFailure.integrity
        }
        for original in resource.originals {
            let file = folder.appendingPathComponent(original.filename)
            guard try existingFileSize(file) == original.byteCount else { throw ResourceFailure.integrity }
            let input = try FileHandle(forReadingFrom: file)
            defer { try? input.close() }
            guard try transfer(input, byteCount: original.byteCount, writing: nil) == original.sha256 else {
                throw ResourceFailure.integrity
            }
        }
        switch resource.kind {
        case .audio:
            guard let original = resource.original, let savedInfo = resource.audio,
                  try audioInfo(at: folder.appendingPathComponent(original.filename)) == savedInfo else {
                throw ResourceFailure.integrity
            }
            if let transcript = resource.transcriptOriginal {
                _ = try readText(at: folder.appendingPathComponent(transcript.filename))
            }
        case .text:
            _ = try readText(at: folder.appendingPathComponent("original.txt"))
        case .studyPackage:
            guard try readPackage(at: folder.appendingPathComponent("original.json")).identity == resource.package else {
                throw ResourceFailure.integrity
            }
        case .link:
            break
        }
    }

    private static func readText(at file: URL) throws -> String {
        guard try existingFileSize(file) <= maxTextBytes else { throw ResourceFailure.tooLarge }
        let data = try Data(contentsOf: file)
        guard let decoded = String(data: data, encoding: .utf8), !decoded.contains("\0"),
              !decoded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw ResourceFailure.invalidText }
        return decoded
    }

    private static func readPackage(at file: URL) throws -> PersonalContentPackage {
        guard try existingFileSize(file) <= maxTextBytes else { throw ResourceFailure.tooLarge }
        return try PersonalContentPackage.decode(Data(contentsOf: file))
    }

    private static func audioInfo(at url: URL) throws -> ResourceAudioInfo {
        do {
            let audio = try AVAudioFile(forReading: url)
            let format = audio.fileFormat
            let duration = (Double(audio.length) / format.sampleRate * 1_000).rounded(.down)
            guard duration.isFinite, duration >= 1, duration <= 24 * 60 * 60 * 1_000,
                  format.channelCount > 0, format.channelCount <= 32,
                  format.sampleRate.isFinite, format.sampleRate > 0, format.sampleRate <= 384_000,
                  let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 256)
            else { throw ResourceFailure.invalidAudio }
            try audio.read(into: buffer)
            guard buffer.frameLength > 0 else { throw ResourceFailure.invalidAudio }
            let fourCC = format.streamDescription.pointee.mFormatID.bigEndian
            let codec = withUnsafeBytes(of: fourCC) { String(decoding: $0, as: UTF8.self) }
            return ResourceAudioInfo(durationMs: Int64(duration), codec: codec,
                                     sampleRate: format.sampleRate, channels: Int(format.channelCount))
        } catch {
            throw ResourceFailure.invalidAudio
        }
    }
}
