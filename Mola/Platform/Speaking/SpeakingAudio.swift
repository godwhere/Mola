import AVFoundation
import CryptoKit
import Foundation
import Observation

enum SpeakingAudioError: LocalizedError {
    case permissionDenied, unavailable, noValidAudio, mismatchedRecording, invalidRecordingState, busy

    var errorDescription: String? {
        switch self {
        case .permissionDenied: "请在系统设置允许「雅思魔啦」使用麦克风，再开始录音。"
        case .unavailable: "音频设备或存储暂不可用。请检查输入设备和可用空间。"
        case .noValidAudio: "没有可回放的录音。可以保留待恢复文件，或丢弃后重新录制。"
        case .mismatchedRecording: "找不到与这次练习关联的录音。"
        case .invalidRecordingState: "请先保存或丢弃上一次录音。"
        case .busy: "请先结束口语录音，再恢复或删除学习数据。"
        }
    }
}

struct SpeakingMediaStore {
    struct Metadata {
        let duration: TimeInterval
        let sha256: String
    }

    let mediaDirectory: URL
    private let files = FileManager.default

    static func recoveryDirectory(for mediaDirectory: URL) -> URL {
        mediaDirectory.deletingLastPathComponent().appendingPathComponent("SpeakingRecovery", isDirectory: true)
    }

    func stagingURL(for session: SpeakingRecordingSession) throws -> URL {
        let directory = Self.recoveryDirectory(for: mediaDirectory)
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [
            .protectionKey: FileProtectionType.completeUnlessOpen
        ])
        return directory.appendingPathComponent(session.stagingFileName)
    }

    func finalize(_ session: SpeakingRecordingSession) throws -> Metadata {
        let staging = try stagingURL(for: session)
        let final = mediaDirectory.appendingPathComponent(session.finalRelativePath)
        let wasMoved = files.fileExists(atPath: final.path)
        let source = wasMoved ? final : staging
        let metadata = try inspect(source, limit: session.recordingLimit)
        if !wasMoved {
            try files.createDirectory(at: final.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.moveItem(at: staging, to: final)
        }
        try files.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: final.path)
        return metadata
    }

    func playbackURL(for attempt: SpeakingAttempt) throws -> URL {
        let url = mediaDirectory.appendingPathComponent(attempt.relativeAudioPath)
        let metadata = try inspect(url, limit: attempt.recordingLimit)
        guard metadata.sha256 == attempt.sha256 else { throw SpeakingAudioError.mismatchedRecording }
        return url
    }

    func discard(_ session: SpeakingRecordingSession) throws {
        let staged = try stagingURL(for: session)
        let final = mediaDirectory.appendingPathComponent(session.finalRelativePath)
        for url in [staged, final] where files.fileExists(atPath: url.path) {
            try files.removeItem(at: url)
        }
    }

    private func inspect(_ url: URL, limit: TimeInterval) throws -> Metadata {
        let values: URLResourceValues
        do {
            values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        } catch CocoaError.fileReadNoSuchFile {
            throw SpeakingAudioError.noValidAudio
        }
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0, size <= 4_000_000 else {
            throw SpeakingAudioError.noValidAudio
        }
        let audio: AVAudioFile
        do {
            audio = try AVAudioFile(forReading: url)
        } catch {
            throw SpeakingAudioError.noValidAudio
        }
        let format = audio.processingFormat
        let duration = Double(audio.length) / format.sampleRate
        guard audio.fileFormat.settings[AVFormatIDKey] as? UInt32 == kAudioFormatMPEG4AAC,
              duration >= 0.2, duration <= limit + 1,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2_048) else {
            throw SpeakingAudioError.noValidAudio
        }
        do {
            try audio.read(into: buffer)
            guard buffer.frameLength > 0 else { throw SpeakingAudioError.noValidAudio }
            audio.framePosition = max(0, audio.length - Int64(buffer.frameCapacity))
            try audio.read(into: buffer)
            guard buffer.frameLength > 0 else { throw SpeakingAudioError.noValidAudio }
        } catch {
            throw SpeakingAudioError.noValidAudio
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return Metadata(duration: duration, sha256: hash)
    }
}

@MainActor
final class SpeakingAudioRecorder: NSObject, AVAudioRecorderDelegate {
    private var recorder: AVAudioRecorder?
    private var recordingLimit = SpeakingRecordingSession.maximumDuration
    private var session: AVAudioSession { AVAudioSession.sharedInstance() }
    var didStop: ((Bool) -> Void)?

    var elapsed: TimeInterval { recorder?.currentTime ?? 0 }
    var hasPermission: Bool { AVAudioApplication.shared.recordPermission == .granted }

    func askForPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    func start(url: URL, recordingLimit: TimeInterval) throws {
        do {
            if #available(iOS 26.0, *) {
                try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
            } else {
                try session.setCategory(.playAndRecord, mode: .default, options: .defaultToSpeaker)
            }
            try session.setActive(true)
            let newRecorder = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
                AVEncoderBitRateKey: 96_000
            ])
            newRecorder.isMeteringEnabled = true
            newRecorder.delegate = self
            recorder = newRecorder
            self.recordingLimit = recordingLimit
            guard newRecorder.prepareToRecord() else { throw SpeakingAudioError.unavailable }
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUnlessOpen], ofItemAtPath: url.path
            )
            guard newRecorder.record(forDuration: recordingLimit) else {
                throw SpeakingAudioError.unavailable
            }
        } catch {
            if recorder == nil {
                deactivateSession()
            } else {
                stop()
            }
            throw error
        }
    }

    func pause() { recorder?.pause() }

    func resume(at elapsed: TimeInterval) throws {
        let remaining = recordingLimit - elapsed
        guard remaining > 0, recorder?.record(forDuration: remaining) == true else {
            throw SpeakingAudioError.unavailable
        }
    }

    func stop() {
        guard let recorder else { return }
        self.recorder = nil
        recorder.delegate = nil
        recorder.stop()
        deactivateSession()
    }

    func inputLevel() -> Double {
        guard let recorder else { return 0 }
        recorder.updateMeters()
        return min(1, max(0, (Double(recorder.averagePower(forChannel: 0)) + 60) / 60))
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        reportStop(ObjectIdentifier(recorder), success: flag)
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: (any Error)?) {
        reportStop(ObjectIdentifier(recorder), success: false)
    }

    private nonisolated func reportStop(_ identifier: ObjectIdentifier, success: Bool) {
        Task { @MainActor [weak self] in
            guard let self, let recorder = self.recorder, ObjectIdentifier(recorder) == identifier else { return }
            didStop?(success)
        }
    }
}

@MainActor
@Observable
final class SpeakingAudioPlayer: NSObject, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    private var workID: UUID?
    private(set) var isPlaying = false

    var position: TimeInterval { player?.currentTime ?? 0 }
    var duration: TimeInterval { player?.duration ?? 0 }

    func load(_ url: URL) throws {
        close()
        let newPlayer = try AVAudioPlayer(contentsOf: url)
        newPlayer.delegate = self
        player = newPlayer
        workID = SpeakingWorkRegistry.shared.register { [weak self] in self?.close() }
    }

    func toggle() throws {
        guard let player else { throw SpeakingAudioError.noValidAudio }
        if isPlaying {
            pause()
        } else {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            if position >= duration { player.currentTime = 0 }
            guard player.play() else {
                deactivateSession()
                throw SpeakingAudioError.unavailable
            }
            isPlaying = true
        }
    }

    func seek(to position: TimeInterval) { player?.currentTime = position }

    func pause() {
        guard isPlaying else { return }
        player?.pause()
        endPlayback()
    }

    func close() {
        if let workID { SpeakingWorkRegistry.shared.unregister(workID) }
        workID = nil
        player?.stop()
        player = nil
        if isPlaying { endPlayback() }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let identifier = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let player = self.player, ObjectIdentifier(player) == identifier else { return }
            player.currentTime = 0
            endPlayback()
        }
    }

    private func endPlayback() {
        isPlaying = false
        deactivateSession()
    }
}

@MainActor
private func deactivateSession() {
    do {
        try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    } catch {
        // The OS may have already released the session during an interruption.
    }
}
