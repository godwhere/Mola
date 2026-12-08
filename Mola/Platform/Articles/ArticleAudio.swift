import AVFoundation
import CryptoKit
import Foundation

struct ArticleMediaStore {
    struct Metadata {
        let duration: TimeInterval
        let sha256: String
    }

    let mediaDirectory: URL
    private let files = FileManager.default

    static func recoveryDirectory(for mediaDirectory: URL) -> URL {
        mediaDirectory.deletingLastPathComponent().appendingPathComponent("ArticleRecovery", isDirectory: true)
    }

    func stagingURL(for session: ArticleRecordingSession) throws -> URL {
        let directory = Self.recoveryDirectory(for: mediaDirectory)
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.protectionKey: FileProtectionType.completeUnlessOpen])
        return directory.appendingPathComponent(session.stagingFileName)
    }

    func finalize(_ session: ArticleRecordingSession) throws -> Metadata {
        let staging = try stagingURL(for: session)
        let final = mediaDirectory.appendingPathComponent(session.finalRelativePath)
        let alreadyMoved = files.fileExists(atPath: final.path)
        let metadata = try inspect(alreadyMoved ? final : staging, limit: session.recordingLimit)
        if !alreadyMoved {
            try files.createDirectory(at: final.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.moveItem(at: staging, to: final)
        }
        try files.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: final.path)
        return metadata
    }

    func playbackURL(for recording: ArticleRecording) throws -> URL {
        let url = mediaDirectory.appendingPathComponent(recording.relativeAudioPath)
        let metadata = try inspect(url, limit: recording.recordingLimit)
        guard metadata.sha256 == recording.sha256 else { throw SpeakingAudioError.mismatchedRecording }
        return url
    }

    func discard(_ session: ArticleRecordingSession) throws {
        let staged = try stagingURL(for: session)
        let final = mediaDirectory.appendingPathComponent(session.finalRelativePath)
        for url in [staged, final] where files.fileExists(atPath: url.path) { try files.removeItem(at: url) }
    }

    private func inspect(_ url: URL, limit: TimeInterval) throws -> Metadata {
        let values: URLResourceValues
        do {
            values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        } catch CocoaError.fileReadNoSuchFile {
            throw ArticleError.missingRecording
        }
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0, size <= 8_000_000 else { throw SpeakingAudioError.noValidAudio }
        let audio: AVAudioFile
        do { audio = try AVAudioFile(forReading: url) }
        catch { throw SpeakingAudioError.noValidAudio }
        let format = audio.processingFormat
        let duration = Double(audio.length) / format.sampleRate
        guard audio.fileFormat.settings[AVFormatIDKey] as? UInt32 == kAudioFormatMPEG4AAC,
              duration.isFinite, (0.2...limit + 1).contains(duration),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2_048)
        else { throw SpeakingAudioError.noValidAudio }
        do {
            try audio.read(into: buffer)
            guard buffer.frameLength > 0 else { throw SpeakingAudioError.noValidAudio }
            audio.framePosition = max(0, audio.length - Int64(buffer.frameCapacity))
            try audio.read(into: buffer)
            guard buffer.frameLength > 0 else { throw SpeakingAudioError.noValidAudio }
        } catch { throw SpeakingAudioError.noValidAudio }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return Metadata(duration: duration, sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }
}
