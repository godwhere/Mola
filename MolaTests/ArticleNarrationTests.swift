import AVFoundation
import Foundation
import Testing
import UIKit
@testable import Mola

@MainActor
@Suite(.serialized)
struct ArticleNarrationTests {
    @Test func allArticlesAndParagraphsHaveBothAccentsAndFullyDecode() throws {
        let library = try ArticleNarrationLibrary.bundled()
        #expect(library.manifest.schemaVersion == 1)
        #expect(library.manifest.contentVersion == "kokoro-v1-20261118-articles")
        #expect(library.manifest.generator == "Kokoro v1.0")
        #expect(library.manifest.clips.count == 48)
        var checked = Set<ArticleNarrationKey>()
        var files = Set<String>()
        for article in ArticleCatalog.articles {
            let scopes: [String?] = [nil] + article.paragraphs.map { Optional($0.id) }
            for paragraphID in scopes {
                for accent in VocabularyAccent.allCases {
                    let request = try ArticleNarrationRequest.make(article: article, paragraphID: paragraphID, accent: accent)
                    let resource = try library.resource(for: request)
                    #expect(resource.clip.key == request.key)
                    #expect(resource.clip.text == request.text)
                    #expect(resource.clip.voiceID == (accent == .british ? "bf_emma" : "af_heart"))
                    #expect(resource.url.lastPathComponent == request.key.fileName)
                    #expect(checked.insert(request.key).inserted)
                    #expect(files.insert(resource.clip.fileName).inserted)
                    if paragraphID == nil {
                        #expect(request.text == article.paragraphs.map(\.text).joined(separator: "\n\n"))
                        let timeline = try #require(resource.clip.paragraphs)
                        #expect(timeline.map(\.paragraphID) == article.paragraphs.map(\.id))
                        #expect(timeline.first?.startSeconds == 0)
                        for (previous, next) in zip(timeline, timeline.dropFirst()) {
                            #expect(next.startSeconds >= previous.endSeconds)
                        }
                    } else {
                        #expect(request.text == article.paragraphs.first { $0.id == paragraphID }?.text)
                    }
                    let file = try AVAudioFile(forReading: resource.url)
                    #expect(file.fileFormat.settings[AVFormatIDKey] as? UInt32 == kAudioFormatMPEG4AAC)
                    #expect(file.length > 0)
                    let duration = Double(file.length) / file.processingFormat.sampleRate
                    #expect(abs(duration - resource.clip.durationSeconds) <= 0.35)
                    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4_096))
                    var decoded: AVAudioFramePosition = 0
                    var hasSignal = false
                    while file.framePosition < file.length {
                        try file.read(into: buffer)
                        #expect(buffer.frameLength > 0)
                        guard buffer.frameLength > 0 else { break }
                        decoded += AVAudioFramePosition(buffer.frameLength)
                        if let samples = buffer.floatChannelData?[0], !hasSignal {
                            hasSignal = (0..<Int(buffer.frameLength)).contains { abs(samples[$0]) > 0.0001 }
                        }
                    }
                    #expect(decoded == file.length)
                    #expect(hasSignal)
                }
            }
        }
        #expect(checked == Set(library.manifest.clips.map(\.key)))
        #expect(files.count == 48)
    }

    @Test func missingVersionChangedTextAndUnknownParagraphNeverFallBack() throws {
        let article = ArticleCatalog.sharedTable
        let request = try ArticleNarrationRequest.make(article: article, paragraphID: "p1", accent: .british)
        let clip = fixtureClip(request)
        let library = try fixtureLibrary([clip])
        #expect(try library.clip(for: request).fileName == request.key.fileName)
        #expect(throws: ArticleNarrationIssue.missingClip) { try library.resource(for: request) }
        let american = try ArticleNarrationRequest.make(article: article, paragraphID: "p1", accent: .american)
        #expect(throws: ArticleNarrationIssue.missingClip) { try library.clip(for: american) }
        let otherArticle = try ArticleNarrationRequest.make(article: ArticleCatalog.twentyMinutes, paragraphID: "p1", accent: .british)
        #expect(throws: ArticleNarrationIssue.missingClip) { try library.clip(for: otherArticle) }
        let otherVersion = ArticleNarrationRequest(key: ArticleNarrationKey(articleID: article.id, articleVersion: article.version + 1,
                                                                           paragraphID: "p1", accent: .british), text: request.text)
        #expect(throws: ArticleNarrationIssue.contentChanged) { try library.clip(for: otherVersion) }
        let changed = ArticleNarrationRequest(key: request.key, text: request.text + " Another sentence.")
        #expect(throws: ArticleNarrationIssue.contentChanged) { try library.clip(for: changed) }
        #expect(throws: ArticleNarrationIssue.contentChanged) {
            try ArticleNarrationRequest.make(article: article, paragraphID: "missing", accent: .british)
        }
        #expect(throws: ArticleNarrationIssue.invalidManifest) { try fixtureLibrary([clip, clip]) }
    }

    @Test func unavailableOrChangedAudioShowsAnIssueWithoutPlaying() throws {
        let request = try ArticleNarrationRequest.make(article: ArticleCatalog.sharedTable, paragraphID: nil, accent: .british)
        let player = ArticleNarrationPlayer(library: try fixtureLibrary([fixtureClip(request)]))
        player.play(request)
        #expect(player.phase == .idle)
        #expect(player.activeKey == nil)
        #expect(player.issue == ArticleNarrationIssue.missingClip.localizedDescription)
        player.play(ArticleNarrationRequest(key: request.key, text: "An older saved article."))
        #expect(player.phase == .idle)
        #expect(player.issue == ArticleNarrationIssue.contentChanged.localizedDescription)
    }

    @Test func pauseResumeStopAndRapidScopeChangesUseOnlyTheSelectedClip() async throws {
        let article = ArticleCatalog.sharedTable
        let full = try ArticleNarrationRequest.make(article: article, paragraphID: nil, accent: .british)
        let paragraph = try ArticleNarrationRequest.make(article: article, paragraphID: "p2", accent: .american)
        let player = ArticleNarrationPlayer(library: try ArticleNarrationLibrary.bundled())
        defer { player.stop() }
        player.play(full)
        #expect(player.statusValue == "playing:british:\(article.id):full")
        try await Task.sleep(for: .milliseconds(300))
        player.pauseOrResume()
        #expect(player.statusValue == "paused:british:\(article.id):full")
        let pausedPosition = player.position
        #expect(pausedPosition > 0)
        #expect(player.duration > pausedPosition)
        try await Task.sleep(for: .milliseconds(50))
        #expect(player.position == pausedPosition)
        player.pauseOrResume()
        #expect(player.statusValue == "playing:british:\(article.id):full")
        #expect(player.position >= pausedPosition)
        try await Task.sleep(for: .milliseconds(300))
        #expect(player.position > pausedPosition + 0.1)
        player.play(paragraph)
        #expect(player.statusValue == "playing:american:\(article.id):p2")
        #expect(player.activeKey == paragraph.key)
        player.play(full)
        #expect(player.activeKey == full.key)
        player.stop()
        #expect(player.phase == .idle)
        #expect(player.activeKey == nil)
        #expect(player.position == 0 && player.duration == 0)
        player.pauseOrResume()
        #expect(player.phase == .idle)
        #expect(player.issue == nil)
    }

    @Test func backgroundAndInterruptionStopWithoutAutomaticResume() async throws {
        let request = try ArticleNarrationRequest.make(article: ArticleCatalog.sharedTable, paragraphID: nil, accent: .british)
        let player = ArticleNarrationPlayer(library: try ArticleNarrationLibrary.bundled())
        defer { player.stop() }
        player.play(request)
        try #require(player.phase == .playing)
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        try await waitForStop(player)
        #expect(player.activeKey == nil)
        player.play(request)
        try #require(player.phase == .playing)
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil,
                                        userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
        try await waitForStop(player)
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil,
                                        userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue])
        try await Task.sleep(for: .milliseconds(20))
        #expect(player.phase == .idle)
        #expect(player.activeKey == nil)
        player.play(request)
        try #require(player.phase == .playing)
        NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil,
                                        userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue])
        try await waitForStop(player)
    }

    private func waitForStop(_ player: ArticleNarrationPlayer) async throws {
        for _ in 0..<50 where player.phase != .idle {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(player.phase == .idle)
    }

    private func fixtureClip(_ request: ArticleNarrationRequest) -> ArticleNarrationClip {
        ArticleNarrationClip(articleID: request.key.articleID, articleVersion: request.key.articleVersion,
                             paragraphID: request.key.paragraphID, accent: request.key.accent, text: request.text,
                             voiceID: "bf_emma", fileName: request.key.fileName, durationSeconds: 10)
    }

    private func fixtureLibrary(_ clips: [ArticleNarrationClip]) throws -> ArticleNarrationLibrary {
        let manifest = ArticleNarrationManifest(schemaVersion: 1, contentVersion: "test", generator: "test", clips: clips)
        return try ArticleNarrationLibrary(manifestData: JSONEncoder().encode(manifest), resource: { _ in nil })
    }
}
