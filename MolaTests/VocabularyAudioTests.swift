import Foundation
import Testing
@testable import Mola

@MainActor
struct VocabularyAudioTests {
    @Test func cloudflareDownloadsAreLimitedToTheConfiguredHTTPSObject() throws {
        let host = "mola-audio.example.workers.dev"
        let root = try #require(URL(string: "https://\(host)"))
        let origin = try #require(VocabularyRemoteOrigin(url: root))
        let version = "release1"
        let object = "packs/words-01-01.zip"
        #expect(origin.accepts(URL(string: "https://\(host)/vocab/\(version)/\(object)?sig=example"),
                               version: version, object: object))
        #expect(!origin.accepts(URL(string: "https://other.example.workers.dev/vocab/\(version)/\(object)"),
                                version: version, object: object))
        #expect(!origin.accepts(URL(string: "https://\(host)/vocab/older-release/\(object)"),
                                version: version, object: object))
        #expect(VocabularyRemoteOrigin(url: try #require(URL(string: "http://\(host)"))) == nil)
        #expect(VocabularyRemoteOrigin(url: try #require(URL(string: "https://\(host).example.net"))) == nil)
    }

    @Test func cosPilotIndexCoversTheEntireFoundationBook() throws {
        let index = try VocabularyRemoteIndex.bundled(pilot: true)
        let library = try VocabularyAudioLibrary.bundled()
        var settings = VocabularySettings()
        settings.bookID = "ielts-foundation"
        let entryIDs = Set(VocabularyCatalog.entries(settings: settings).map(\.id))
        let packIDs = Set(index.books[settings.bookID] ?? [])
        #expect(entryIDs.count == 25)
        #expect(packIDs.count == 2)
        #expect(index.contentVersion == library.manifest.contentVersion)
        let wanted = library.manifest.clips.filter { entryIDs.contains($0.entryID) }
        #expect(Set(index.clips.keys) == Set(wanted.map(\.fileName)))
        #expect(wanted.count == 104)
        let fullIndex = try VocabularyRemoteIndex.bundled()
        for clip in wanted {
            let remote = try #require(index.clips[clip.fileName])
            #expect(packIDs.contains(remote.packID))
            #expect(fullIndex.clips[clip.fileName]?.artifact.sha256 == remote.artifact.sha256)
        }
    }

    @Test func fullCOSReleaseCoversEveryWordUsageAccentAndExample() throws {
        let library = try VocabularyAudioLibrary.bundled()
        let index = try VocabularyRemoteIndex.bundled()
        #expect(library.manifest.schemaVersion == 1)
        #expect(!library.manifest.contentVersion.isEmpty)
        #expect(library.manifest.generator == "Kokoro v1.0")
        let imported = try ImportedLearningCatalog.load()
        let importedIDs = Set(imported.vocabulary.map(\.id))
        #expect(importedIDs.count == 8_425)
        #expect(library.manifest.clips.filter { !importedIDs.contains($0.entryID) }.count == 104)
        #expect(library.manifest.clips.count == 33_804)
        #expect(index.contentVersion == library.manifest.contentVersion)
        #expect(index.packs.count == 38)
        var checked = Set<VocabularyAudioKey>()
        var files = Set<String>()
        var usages = 0
        for entry in VocabularyCatalog.learningEntries {
            let detail = try #require(entry.lexical)
            usages += detail.usages.count
            for usage in detail.usages {
                for accent in VocabularyAccent.allCases {
                    for kind in VocabularyAudioKind.allCases {
                        let request = try VocabularyAudioRequest.make(entry: entry, usageID: usage.id, accent: accent, kind: kind)
                        let clip = try library.clip(for: request)
                        #expect(clip.key == request.key)
                        #expect(clip.text == (kind == .word ? entry.text : usage.example))
                        #expect(clip.ipa == detail.pronunciation(accent: accent, usageID: usage.id)?.ipa)
                        #expect(checked.insert(request.key).inserted)
                        #expect(files.insert(clip.fileName).inserted)
                    }
                }
            }
        }
        #expect(usages == 8_451)
        #expect(checked == Set(library.manifest.clips.map(\.key)))
        #expect(files == Set(index.clips.keys))
        #expect(Set(index.books.keys) == Set(VocabularyCatalog.books.map(\.id)))
        for book in VocabularyCatalog.books {
            var settings = VocabularySettings()
            settings.bookID = book.id
            let entryIDs = Set(VocabularyCatalog.entries(settings: settings).map(\.id))
            let wanted = library.manifest.clips.filter { entryIDs.contains($0.entryID) }.map(\.fileName)
            let packIDs = Set(index.books[book.id] ?? [])
            let packed = index.clips.filter { packIDs.contains($0.value.packID) }.keys
            #expect(Set(wanted) == Set(packed))
        }
        #expect(throws: VocabularyAudioIssue.missingClip) {
            let entry = try #require(VocabularyCatalog.entry(id: "schedule"))
            try library.resource(for: VocabularyAudioRequest.make(entry: entry, usageID: "default", accent: .british, kind: .example))
        }
    }

    @Test func homographsAndPastReadHaveDistinctFilesWithTheExpectedPronunciation() throws {
        let library = try VocabularyAudioLibrary.bundled()
        let read = try #require(VocabularyCatalog.entry(id: "read"))
        for accent in VocabularyAccent.allCases {
            let present = try library.clip(for: VocabularyAudioRequest.make(entry: read, usageID: "default", accent: accent, kind: .word))
            let past = try library.clip(for: VocabularyAudioRequest.make(entry: read, usageID: "past", accent: accent, kind: .word))
            let pastSentence = try library.clip(for: VocabularyAudioRequest.make(entry: read, usageID: "past", accent: accent, kind: .example))
            #expect(present.text == "read" && past.text == "read")
            #expect(present.ipa == "riːd" && past.ipa == "red")
            #expect(present.fileName != past.fileName)
            #expect(past.fileName != pastSentence.fileName)
            #expect(pastSentence.text == "I read the whole article yesterday.")
        }
        for (firstID, secondID) in [("record-noun", "record-verb"), ("lead-guide", "lead-metal")] {
            let first = try #require(VocabularyCatalog.entry(id: firstID))
            let second = try #require(VocabularyCatalog.entry(id: secondID))
            for accent in VocabularyAccent.allCases {
                let firstClip = try library.clip(for: VocabularyAudioRequest.make(entry: first, usageID: "default", accent: accent, kind: .word))
                let secondClip = try library.clip(for: VocabularyAudioRequest.make(entry: second, usageID: "default", accent: accent, kind: .word))
                #expect(firstClip.text == secondClip.text)
                #expect(firstClip.ipa != secondClip.ipa)
                #expect(firstClip.fileName != secondClip.fileName)
            }
        }
    }

    @Test func missingFilesMissingAccentAndChangedSnapshotNeverUseAnotherClip() throws {
        let entry = try #require(VocabularyCatalog.entry(id: "schedule"))
        let request = try VocabularyAudioRequest.make(entry: entry, usageID: "default", accent: .british, kind: .word)
        let clip = fixtureClip(request)
        let library = try fixtureLibrary([clip])
        #expect(try library.clip(for: request).fileName == request.key.fileName)
        #expect(throws: VocabularyAudioIssue.missingClip) { try library.resource(for: request) }
        let american = try VocabularyAudioRequest.make(entry: entry, usageID: "default", accent: .american, kind: .word)
        #expect(throws: VocabularyAudioIssue.missingClip) { try library.clip(for: american) }
        let changedText = VocabularyAudioRequest(key: request.key, text: "a different word", ipa: request.ipa)
        #expect(throws: VocabularyAudioIssue.contentChanged) { try library.clip(for: changedText) }
        let changedIPA = VocabularyAudioRequest(key: request.key, text: request.text, ipa: "red")
        #expect(throws: VocabularyAudioIssue.contentChanged) { try library.clip(for: changedIPA) }
        #expect(throws: VocabularyAudioIssue.invalidManifest) { try fixtureLibrary([clip, clip]) }
    }

    @Test func legacySnapshotsRequireMatchingVisibleWordSenseAndExample() throws {
        let current = try #require(VocabularyCatalog.entry(id: "schedule"))
        let legacy = VocabularyEntry(id: current.id, text: current.text, meaning: current.meaning,
                                     example: current.example, translation: current.translation)
        let request = try VocabularyAudioRequest.make(entry: legacy, usageID: "default", accent: .british, kind: .example,
                                                      displayedText: legacy.example)
        let modern = try VocabularyAudioRequest.make(entry: current, usageID: "default", accent: .british, kind: .example)
        #expect(request == modern)
        let changed = VocabularyEntry(id: legacy.id, text: legacy.text, meaning: legacy.meaning,
                                      example: "This older sentence has different words.", translation: legacy.translation)
        #expect(throws: VocabularyAudioIssue.contentChanged) {
            try VocabularyAudioRequest.make(entry: changed, usageID: "default", accent: .british, kind: .example)
        }
        let otherSense = VocabularyEntry(id: legacy.id, text: legacy.text, meaning: "另一种旧词义",
                                         example: legacy.example, translation: legacy.translation)
        #expect(throws: VocabularyAudioIssue.contentChanged) {
            try VocabularyAudioRequest.make(entry: otherSense, usageID: "default", accent: .british, kind: .word)
        }
        #expect(throws: VocabularyAudioIssue.contentChanged) {
            try VocabularyAudioRequest.make(entry: current, usageID: "default", accent: .british, kind: .example,
                                            displayedText: "The screen is showing different text.")
        }
    }

    @Test func playingTheSameItemStopsAndChangingAccentUsesTheNewItem() throws {
        let entry = try #require(VocabularyCatalog.entry(id: "schedule"))
        let british = try VocabularyAudioRequest.make(entry: entry, usageID: "default", accent: .british, kind: .example)
        let american = try VocabularyAudioRequest.make(entry: entry, usageID: "default", accent: .american, kind: .example)
        let library = try VocabularyAudioLibrary.bundled()
        let clips = try [british, american].map { try library.clip(for: $0) }
        let manifest = VocabularyAudioManifest(schemaVersion: 1, contentVersion: library.manifest.contentVersion,
                                               generator: library.manifest.generator, clips: clips)
        let resources = Bundle(for: AudioFixtureBundle.self)
        let fixture = try VocabularyAudioLibrary(manifestData: JSONEncoder().encode(manifest), resource: {
            resources.url(forResource: $0, withExtension: nil)
        })
        let audio = VocabularyAudioPlayer(library: fixture)
        defer { audio.stop() }
        try audio.toggle(british)
        #expect(audio.playingKey == british.key)
        try audio.toggle(british)
        #expect(audio.playingKey == nil)
        try audio.toggle(british)
        try audio.toggle(american)
        #expect(audio.playingKey == american.key)
        audio.stop()
        #expect(audio.playingKey == nil)
    }

    private final class AudioFixtureBundle: NSObject {}

    private func fixtureClip(_ request: VocabularyAudioRequest) -> VocabularyAudioClip {
        VocabularyAudioClip(entryID: request.key.entryID, usageID: request.key.usageID, accent: request.key.accent,
                            kind: request.key.kind, text: request.text, ipa: request.ipa, fileName: request.key.fileName,
                            voiceID: "test-voice", durationSeconds: 1)
    }

    private func fixtureLibrary(_ clips: [VocabularyAudioClip]) throws -> VocabularyAudioLibrary {
        let manifest = VocabularyAudioManifest(schemaVersion: 1, contentVersion: "test", generator: "Kokoro v1.0", clips: clips)
        return try VocabularyAudioLibrary(manifestData: JSONEncoder().encode(manifest), resource: { _ in nil })
    }
}
