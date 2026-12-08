import AVFoundation
import CryptoKit
import Foundation
import Testing
@testable import Mola

@MainActor
struct ResourceTests {
    @Test func legacyWebBookmarksSurviveBackupAndCanBeRemovedWithoutDeletingTheLink() throws {
        let place = try ResourceTestDirectory()
        defer { place.remove() }
        let repository = ResourceTestRepository()
        let store = try place.open(repository: repository)
        let source = ResourceSource(kind: .external, address: "https://example.org/reading")
        try ResourceUseCases.addLink(title: "Reading materials", source: source, in: store)
        let link = try #require(store.state.resources.items.first)
        let legacyJSON = try JSONSerialization.data(withJSONObject: [
            "items": try JSONSerialization.jsonObject(with: JSONEncoder().encode([link])), "pendingImports": [], "transcripts": []
        ])
        let legacy = try JSONDecoder().decode(ResourceState.self, from: legacyJSON)
        try store.update { $0.resources = legacy }
        let item = try #require(FavoriteUseCases.items(in: store).first)
        #expect(item.kind == .link && item.favoriteTarget == .resourceLink(link.id))
        #expect(item.text == link.title && item.note == source.address)
        #expect(try FavoriteUseCases.save([item], in: store) == 0)

        try FavoriteUseCases.remove(item, in: store)
        let reopened = try place.open(repository: repository)
        #expect(FavoriteUseCases.items(in: reopened).isEmpty)
        #expect(reopened.state.resources.items.first?.source == source)
        let backup = try MolaBackupFile.write(reopened.state, includeRecordings: false, mediaDirectory: reopened.mediaDirectory)
        defer { backup.discard() }
        let restored = try MolaBackupFile.prepareRestore(from: backup.url, beside: reopened.mediaDirectory)
        defer { restored.discard() }
        #expect(restored.state.resources.items.map(\.id) == [link.id])
        #expect(!restored.state.resources.isBookmarked(link))

        try FavoriteUseCases.toggle(item, in: reopened)
        #expect(FavoriteUseCases.contains(.resourceLink(link.id), in: reopened))
        try FavoriteUseCases.toggle(item, in: reopened)
        try ResourceUseCases.addLink(title: "Existing URL", source: source, in: reopened)
        #expect(FavoriteUseCases.items(in: reopened).map(\.id) == [link.id])
        #expect(reopened.state.resources.items.map(\.title) == [link.title])
        #expect(reopened.state.learning.expressions.isEmpty)
    }

    @Test func webBookmarksKeepPrivateResourceSyncSeparateFromExpressions() throws {
        let place = try ResourceTestDirectory()
        defer { place.remove() }
        let store = try place.open()
        let owner = store.state.profile.id
        let source = ResourceSource(kind: .external, address: "https://example.org/private")
        try ResourceUseCases.addLink(title: "Private source", source: source, in: store)
        let item = try #require(FavoriteUseCases.items(in: store).first)
        let expressionsOnly = ManagedSyncSelection(records: false, drafts: false, expressions: true)
        #expect(try ManagedStudyProjection.capture(store.state, accountID: owner, selection: expressionsOnly).isEmpty)
        let resourcesOnly = ManagedSyncSelection(records: false, drafts: false, expressions: false, privateResources: true)
        let record = try #require(try ManagedStudyProjection.capture(store.state, accountID: owner, selection: resourcesOnly).values.first)
        #expect(record.key.type == "resource" && record.key.id == item.id)
        try FavoriteUseCases.remove(item, in: store)
        let after = try ManagedStudyProjection.capture(store.state, accountID: owner, selection: resourcesOnly)
        #expect(after[record.key]?.payload == record.payload)
        var archive = ManagedSyncArchive(accountID: owner)
        archive.selection = resourcesOnly
        let remote = ManagedRemoteRecord(seq: 1, entityType: record.key.type, entityID: record.key.id, serverRevision: 1,
                                         schemaVersion: 1, kind: "upsert", payload: record.payload)
        let merged = try ManagedStudyProjection.stage([record.key: remote], archive: archive, retaining: store.state)
        let retained = try #require(merged.resources.items.first)
        #expect(retained.source == source && !merged.resources.isBookmarked(retained))
    }

    @Test func failedRegistrationCanBeCompletedAfterReopening() async throws {
        let place = try ResourceTestDirectory()
        defer { place.remove() }
        let repository = ResourceTestRepository()
        let store = try place.open(repository: repository)
        let input = place.root.appendingPathComponent("article.txt")
        try Data("The original stays intact.".utf8).write(to: input)
        let draft = try ResourceFiles.prepare(selected: input, additionalTranscript: nil, mediaDirectory: store.mediaDirectory)
        let profile = ResourceUseCases.ProfileSnapshot(store)
        repository.failOnSaveNumber = 2

        await #expect(throws: ResourceTestFailure.write) {
            try await ResourceUseCases.confirmImport(draft, title: "原文", source: ResourceSource(), transcriptSource: nil,
                                                     profile: profile, in: store)
        }
        #expect(store.state.resources.items.isEmpty)
        #expect(store.state.resources.pendingImports.map(\.id) == [draft.id])
        let reopened = try place.open(repository: repository)
        let resource = try await ResourceUseCases.finishImport(draft.id, in: reopened)

        #expect(reopened.state.resources.pendingImports.isEmpty)
        #expect(reopened.state.resources.items.map(\.id) == [draft.id])
        #expect(try ResourceFiles.text(for: resource, mediaDirectory: reopened.mediaDirectory) == "The original stays intact.")
        #expect(try String(contentsOf: input, encoding: .utf8) == "The original stays intact.")
    }

    @Test func transcriptChangeKeepsOldBoundsAndOriginalAudio() async throws {
        let place = try ResourceTestDirectory()
        defer { place.remove() }
        let store = try place.open()
        let audio = place.root.appendingPathComponent("sample.m4a")
        let attachment = place.root.appendingPathComponent("transcript.txt")
        try writeAudio(at: audio)
        try Data("Original words.".utf8).write(to: attachment)
        let draft = try ResourceFiles.prepare(selected: audio, additionalTranscript: attachment,
                                               mediaDirectory: store.mediaDirectory)
        let resource = try await ResourceUseCases.confirmImport(
            draft, title: "精听原件", source: ResourceSource(), transcriptSource: ResourceSource(),
            profile: ResourceUseCases.ProfileSnapshot(store), in: store
        )
        let duration = try #require(resource.audio?.durationMs)
        let segment = ResourceTimeRange(startMs: 0, endMs: 250, text: "Original words.")
        let first = try ResourceUseCases.saveTranscript(for: resource.id, basedOn: nil, text: "Original words.",
                                                       segments: [segment], in: store)
        let revision = try ResourceUseCases.saveTranscript(for: resource.id, basedOn: first.id, text: "Corrected words.",
                                                          segments: [segment], in: store)

        #expect(throws: ResourceFailure.invalidTimeRange) {
            try ResourceTranscriptRevision.validate([
                ResourceTimeRange(startMs: 30, endMs: duration + 1, text: "Beyond the source.")
            ], durationMs: duration)
        }
        #expect(revision.segments.isEmpty)
        #expect(store.state.resources.transcripts.first?.segments == [segment])
        let original = try #require(resource.original)
        let saved = try ResourceFiles.originalURL(original, in: resource, mediaDirectory: store.mediaDirectory)
        #expect(try Data(contentsOf: saved) == Data(contentsOf: audio))
        #expect(try ResourceFiles.text(for: resource, mediaDirectory: store.mediaDirectory, transcript: true) == "Original words.")
    }

    @Test func backupRoundTripIncludesChosenRecordingsAndPreservesOnlyCacheOnCleanup() async throws {
        let place = try ResourceTestDirectory()
        defer { place.remove() }
        let store = try place.open()
        let original = place.root.appendingPathComponent("article.txt")
        try Data("Stable reading text.".utf8).write(to: original)
        let draft = try ResourceFiles.prepare(selected: original, additionalTranscript: nil, mediaDirectory: store.mediaDirectory)
        let item = try await ResourceUseCases.confirmImport(
            draft, title: "文章", source: ResourceSource(), transcriptSource: nil,
            profile: ResourceUseCases.ProfileSnapshot(store), in: store
        )
        let recordingID = UUID()
        let recordingFolder = store.mediaDirectory.appendingPathComponent("Recordings")
        try FileManager.default.createDirectory(at: recordingFolder, withIntermediateDirectories: true)
        let recording = recordingFolder.appendingPathComponent("\(recordingID).m4a")
        try writeAudio(at: recording)
        let hash = try SHA256.hash(data: Data(contentsOf: recording)).map { String(format: "%02x", $0) }.joined()
        let attempt = SpeakingAttempt(id: recordingID, profileID: store.state.profile.id, cue: .learningASkill,
                                      mode: .study, previousAttemptID: nil, date: .now, duration: 0.5,
                                      sha256: hash, interruption: nil)
        try store.update { $0.speaking.attempts.append(attempt) }
        let marker = store.cacheDirectory.appendingPathComponent("waveform")
        try Data([0, 1, 2]).write(to: marker)

        try ResourceUseCases.clearCache(in: store)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        #expect(FileManager.default.fileExists(atPath: recording.path))
        #expect(try ResourceFiles.text(for: item, mediaDirectory: store.mediaDirectory) == "Stable reading text.")

        let full = try MolaBackupFile.write(store.state, includeRecordings: true, mediaDirectory: store.mediaDirectory)
        defer { full.discard() }
        let fullPreview = try MolaBackupFile.prepareRestore(from: full.url, beside: store.mediaDirectory)
        defer { fullPreview.discard() }
        #expect(fullPreview.savedRecordings == 1)
        #expect(fullPreview.omittedRecordings == 0)
        #expect(try ResourceFiles.existingFileSize(fullPreview.stagedMedia.appendingPathComponent(attempt.relativeAudioPath)) > 0)

        let partial = try MolaBackupFile.write(store.state, includeRecordings: false, mediaDirectory: store.mediaDirectory)
        defer { partial.discard() }
        let preview = try MolaBackupFile.prepareRestore(from: partial.url, beside: store.mediaDirectory)
        defer { preview.discard() }
        #expect(preview.savedRecordings == 0)
        #expect(preview.omittedRecordings == 1)
        #expect(preview.state.speaking.attempts.map(\.id) == [recordingID])

        let oldRevision = store.revisionCount
        try store.update { $0.profile.dailyMinutes = 20 }
        #expect(throws: ResourceFailure.freshBackupRequired) {
            try ResourceUseCases.restore(preview, savedRevision: oldRevision, in: store)
        }
        #expect(FileManager.default.fileExists(atPath: recording.path))
        try ResourceUseCases.restore(preview, savedRevision: store.revisionCount, in: store)

        #expect(store.state.resources.items.map(\.id) == [item.id])
        #expect(store.state.profile.dailyMinutes == 10)
        #expect(!FileManager.default.fileExists(atPath: recording.path))
        #expect(try ResourceFiles.text(for: item, mediaDirectory: store.mediaDirectory) == "Stable reading text.")
    }

    @Test func changedBackupBytesAndUnsafeFileNamesAreRejected() async throws {
        let place = try ResourceTestDirectory()
        defer { place.remove() }
        let store = try place.open()
        let original = place.root.appendingPathComponent("article.txt")
        try Data("Byte integrity.".utf8).write(to: original)
        let draft = try ResourceFiles.prepare(selected: original, additionalTranscript: nil, mediaDirectory: store.mediaDirectory)
        _ = try await ResourceUseCases.confirmImport(
            draft, title: "读物", source: ResourceSource(), transcriptSource: nil,
            profile: ResourceUseCases.ProfileSnapshot(store), in: store
        )
        let backup = try MolaBackupFile.write(store.state, includeRecordings: false, mediaDirectory: store.mediaDirectory)
        defer { backup.discard() }
        var serialized = try Data(contentsOf: backup.url)
        serialized[serialized.index(before: serialized.endIndex)] ^= 1
        let changed = place.root.appendingPathComponent("changed.molabackup")
        try serialized.write(to: changed)

        #expect(throws: ResourceFailure.integrity) {
            try MolaBackupFile.prepareRestore(from: changed, beside: store.mediaDirectory)
        }
        #expect(!ResourceFiles.acceptsMediaPath("Imports/../original.txt"))
        #expect(!ResourceFiles.acceptsMediaPath("/Recordings/\(UUID()).m4a"))
        #expect(!ResourceFiles.acceptsMediaPath("Imports/\(UUID())/../../Credentials.json"))
        #expect(store.state.resources.items.count == 1)
    }

    @Test func packageRejectsSampleOnlyAndBrokenVersionReferences() throws {
        let sampleOnly = Data(#"{"schemaVersion":1,"sampleOnly":true}"#.utf8)
        #expect(throws: ResourceFailure.samplePackage) { try PersonalContentPackage.decode(sampleOnly) }
        let regular = """
        {"schemaVersion":1,"packageID":"personal.small","version":1,
         "assets":[],"items":[{"id":"q1","version":2,"skill":"reading","examType":"academic",
          "type":"singleChoice","passage":"The workshop is at noon.","prompt":"When?",
          "options":[{"id":"one","text":"Noon"},{"id":"two","text":"Two"}],
          "answer":{"ruleVersion":1,"optionID":"one"},"explanation":"The passage says noon.",
          "rights":{"kind":"original","holder":"Self"}}],
         "lessons":[{"id":"one","version":1,"steps":[
          {"id":"s1","type":"question","itemID":"q1","itemVersion":2}]}]}
        """
        #expect(try PersonalContentPackage.decode(Data(regular.utf8)).identity.itemCount == 1)
        let mismatch = regular.replacingOccurrences(of: #""itemVersion":2"#, with: #""itemVersion":1"#)
        #expect(throws: ResourceFailure.invalidPackage) { try PersonalContentPackage.decode(Data(mismatch.utf8)) }
    }

    private func writeAudio(at url: URL) throws {
        let audio = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 1, AVSampleRateKey: 16_000,
            AVEncoderBitRateKey: 32_000
        ])
        let frameCount: AVAudioFrameCount = 8_000
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: frameCount))
        pcm.frameLength = frameCount
        let tone = try #require(pcm.floatChannelData?[0])
        for sample in 0 ..< Int(frameCount) {
            tone[sample] = 0.2 * sin(Float(sample) * Float.pi * 0.055)
        }
        try audio.write(from: pcm)
    }
}

@MainActor
private struct ResourceTestDirectory {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("MolaResourceTests-\(UUID())")
    let files: StudyMediaFiles

    init() throws {
        files = try StudyMediaFiles(root: root, cacheDirectory: root.appendingPathComponent("Cache"))
    }

    func open(repository: ResourceTestRepository = ResourceTestRepository()) throws -> StudyStore {
        try StudyStore(repository: repository, files: files)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

private enum ResourceTestFailure: Error, Equatable { case write }

@MainActor
private final class ResourceTestRepository: StudyRepository {
    var failOnSaveNumber: Int?
    private var writes = 0
    private var stored = StoredStudy(state: StudyState())

    func load() -> StoredStudy { stored }

    func save(_ state: StudyState, mediaTransactionID: UUID?) throws {
        writes += 1
        if failOnSaveNumber == writes { throw ResourceTestFailure.write }
        stored = StoredStudy(state: state, mediaTransactionID: mediaTransactionID)
    }
}
