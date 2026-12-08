import Foundation
import Network
import Testing
import UIKit
@testable import Mola

@MainActor
struct VocabularyDeviceTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MOLA_VOCAB_DEVICE_FULL"] == "1"))
    func verifyDownloadsAndAirplanePlaybackOnPhone() async throws {
        let signer = try #require(VocabularySignerAccess.configured)
        try #require(try signer.accessCode() != nil)
        let monitor = NWPathMonitor()
        monitor.start(queue: DispatchQueue(label: "Mola.DeviceVocabulary.Network"))
        defer { monitor.cancel() }

        var settings = VocabularySettings()
        settings.bookID = ProcessInfo.processInfo.environment["MOLA_VOCAB_DEVICE_BOOK"] ?? "ielts-core-1000"
        let book = settings.bookID
        let installed = try #require(VocabularyRemoteDownloads.current)
        try #require(installed.index.version == "kokoro-v1-personal-content-v2-full1")
        // Exercise the network path even when the installed app already has every pack.
        let run = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appending(path: "VocabularyDeviceQA-\(run)")
        let local = VocabularyRemoteFiles(cache: root.appending(path: "cache"), offline: root.appending(path: "offline"))
        let identifier = "com.yasimola.vocabulary.device-verifier.\(run)"
        let remote = try freshLoader(using: installed, files: local, identifier: identifier)
        defer {
            remote.pause(book)
            UserDefaults.standard.removeObject(forKey: "\(identifier).books")
            UserDefaults.standard.removeObject(forKey: "\(identifier).running")
            try? FileManager.default.removeItem(at: root)
        }
        let entry = try #require(VocabularyCatalog.entries(settings: settings).first { entry in
            guard let usage = entry.lexical?.usages.first?.id else { return false }
            return VocabularyAccent.allCases.allSatisfy { accent in
                let key = VocabularyAudioKey(entryID: entry.id, usageID: usage, accent: accent, kind: .example)
                guard let clip = remote.index.clips[key.fileName], let pack = remote.index.packs[clip.packID] else { return false }
                return !local.hasPack(pack) && !FileManager.default.fileExists(atPath: cacheFile(clip, in: local).path)
            }
        })
        let usage = try #require(entry.lexical?.usages.first?.id)
        let british = try VocabularyAudioRequest.make(entry: entry, usageID: usage, accent: .british, kind: .example)
        let american = try VocabularyAudioRequest.make(entry: entry, usageID: usage, accent: .american, kind: .example)
        await remote.restore()
        try await waitUntil(seconds: 10, "Restored background transfer state") { !remote.isRestoring }
        let britishRecord = try #require(remote.index.clips[british.key.fileName])
        let americanRecord = try #require(remote.index.clips[american.key.fileName])
        let cacheURL = cacheFile(britishRecord, in: local)
        let emptyOffline = root.appending(path: "empty-offline")
        let cacheOnlyFiles = VocabularyRemoteFiles(cache: local.cache, offline: emptyOffline)
        let cacheOnly = try freshLoader(using: remote, files: cacheOnlyFiles)

        emit("MOLA_FULL_WAITING_FOR_WIFI")
        try await waitUntil(seconds: 180, "Phone is on Wi-Fi and Mola is foregrounded") {
            monitor.currentPath.status == .satisfied && monitor.currentPath.usesInterfaceType(.wifi)
                && UIApplication.shared.applicationState == .active
        }

        if signer.transport.configuration.baseURL.host?.hasSuffix(".workers.dev") == true {
            try await verifyCloudflareConnection(signer)
        }
        try await play(british, remote: remote, waitSeconds: 55)
        let cachedBytes = try Data(contentsOf: cacheURL)
        try #require(britishRecord.artifact.matches(cachedBytes))
        emit("MOLA_FULL_ON_DEMAND_VERIFIED")

        remote.download(book, using: nil)
        try await waitUntil(seconds: 1_200, "Entire book is verified on device") {
            remote.status(for: book)?.isReady == true || remote.issue != nil
        }
        try #require(remote.status(for: book)?.isReady == true, "Offline book failed: \(remote.issue ?? "unknown")")
        try #require(!FileManager.default.fileExists(atPath: cacheFile(americanRecord, in: local).path))
        let packs = try #require(remote.index.books[book])
        let bytes = packs.compactMap { remote.index.packs[$0]?.bytes }.reduce(0, +)
        emit("MOLA_FULL_ENABLE_AIRPLANE \(book) \(packs.count) packs \(bytes) bytes")
        try await waitUntil(seconds: 480, "Phone is offline and Mola is foregrounded") {
            monitor.currentPath.status == .unsatisfied && UIApplication.shared.applicationState == .active
        }

        try await play(british, remote: cacheOnly)
        try #require(monitor.currentPath.status == .unsatisfied)
        emit("MOLA_FULL_OFFLINE_CACHE_VERIFIED")

        let reopened = try freshLoader(using: remote, files: local)
        try await play(american, remote: reopened)
        try #require(monitor.currentPath.status == .unsatisfied)
        emit("MOLA_FULL_OFFLINE_BOOK_VERIFIED")
    }

    private func cacheFile(_ clip: VocabularyRemoteIndex.Clip, in files: VocabularyRemoteFiles) -> URL {
        files.cache.appending(path: "\(clip.artifact.sha256).m4a")
    }

    private func freshLoader(using remote: VocabularyRemoteDownloads, files: VocabularyRemoteFiles,
                             identifier: String = "com.yasimola.vocabulary.device-verifier.\(UUID().uuidString)") throws -> VocabularyRemoteDownloads {
        let origin = try #require(VocabularyRemoteOrigin.configured)
        return VocabularyRemoteDownloads(index: remote.index, origin: origin, files: files, identifier: identifier)
    }

    private func verifyCloudflareConnection(_ signer: VocabularySignerAccess) async throws {
        let url = try signer.transport.route("/v1/vocabulary/media-links")
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode
            emit("MOLA_FULL_SIGNER_HTTP \(status ?? 0)")
            try #require(status == 405, "The phone reached the Cloudflare vocabulary signer")
        } catch let error as URLError {
            emit("MOLA_FULL_SIGNER_NETWORK_ERROR \(error.code.rawValue)")
            throw error
        }
    }

    private func play(_ request: VocabularyAudioRequest, remote: VocabularyRemoteDownloads,
                      waitSeconds: Int = 20) async throws {
        let audio = VocabularyAudioPlayer()
        defer { audio.stop() }
        try audio.toggle(request, remote: remote)
        try await waitUntil(seconds: waitSeconds, "Native audio player starts") {
            audio.playingKey == request.key || audio.issue != nil
        }
        try #require(audio.playingKey == request.key, "Audio failed: \(audio.issue ?? "unknown")")
        try await Task.sleep(for: .milliseconds(500))
    }

    private func waitUntil(seconds: Int, _ detail: String, condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(150))
        }
        try #require(condition(), "\(detail)")
    }

    private func emit(_ marker: String) {
        FileHandle.standardError.write(Data("\n\(marker)\n".utf8))
    }
}
