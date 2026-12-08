import AVFoundation
import CryptoKit
import Foundation
import Testing
@testable import Mola

@MainActor
@Suite(.serialized)
struct ListeningAudioTests {
    @Test func originalAndImportedTracksMatchTheirCatalogAndFullyDecode() throws {
        let library = try ListeningAudioLibrary.bundled()
        let imported = try ImportedLearningCatalog.load()
        let importedIDs = Set(imported.listening.map(\.id))
        #expect(library.manifest.generator == "Kokoro v1.0")
        #expect(!library.manifest.contentVersion.isEmpty)
        #expect(library.manifest.clips.filter { !importedIDs.contains($0.materialID) }.count == 15)
        #expect(library.manifest.clips.count == 15 + imported.listening.count)
        #expect(Set(library.manifest.clips.map(\.materialID)) == Set(LearningCatalog.allMaterials.map(\.id)))
        var utterances = 0
        for material in LearningCatalog.allMaterials {
            let resource = try library.resource(for: material)
            let mapped = try library.currentMaterial(for: material)
            #expect(abs(mapped.duration - material.duration) < 0.000001)
            #expect(mapped.segments.map(\.id) == material.segments.map(\.id))
            for (current, catalog) in zip(mapped.segments, material.segments) {
                #expect(abs(current.start - catalog.start) < 0.000001)
                #expect(abs(current.end - catalog.end) < 0.000001)
            }
            let data = try Data(contentsOf: resource.url)
            #expect(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == resource.clip.sha256)
            let file = try AVAudioFile(forReading: resource.url)
            #expect(file.fileFormat.settings[AVFormatIDKey] as? UInt32 == kAudioFormatMPEG4AAC)
            #expect(file.processingFormat.channelCount == 1)
            #expect(file.processingFormat.sampleRate == 24_000)
            #expect(abs(Double(file.length) / file.processingFormat.sampleRate - mapped.duration) <= 0.04)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4_096))
            var frames: AVAudioFramePosition = 0
            while file.framePosition < file.length {
                try file.read(into: buffer)
                #expect(buffer.frameLength > 0)
                guard buffer.frameLength > 0 else { break }
                frames += AVAudioFramePosition(buffer.frameLength)
            }
            #expect(frames == file.length)
            for segment in mapped.segments {
                #expect(segment.isValid(for: Double(file.length) / file.processingFormat.sampleRate))
                file.framePosition = AVAudioFramePosition(segment.start * file.processingFormat.sampleRate)
                let end = AVAudioFramePosition(segment.end * file.processingFormat.sampleRate)
                var hasSignal = false
                while file.framePosition < end {
                    let count = AVAudioFrameCount(min(Int64(buffer.frameCapacity), end - file.framePosition))
                    try file.read(into: buffer, frameCount: count)
                    guard buffer.frameLength > 0 else { break }
                    if let samples = buffer.floatChannelData?[0] {
                        hasSignal = hasSignal || (0..<Int(buffer.frameLength)).contains { abs(samples[$0]) > 0.001 }
                    }
                }
                #expect(hasSignal)
            }
            utterances += mapped.segments.count
        }
        #expect(utterances == 35 + imported.listening.reduce(0) { $0 + $1.material.segments.count })
        let libraryDialogue = try #require(library.manifest.clips.first { $0.materialID == "test-library" })
        #expect(libraryDialogue.segments.map(\.accent) == ["british", "american", "british", "american", "british", "american", "british", "british"])
        #expect(libraryDialogue.segments.map(\.voiceID) == ["bm_george", "af_heart", "bm_george", "af_heart", "bm_george", "af_heart", "bm_george", "bm_george"])
    }

    @Test func oldSnapshotMapsBySegmentIdentityWithoutRewritingLearningEvidence() throws {
        let library = try ListeningAudioLibrary.bundled()
        let current = LearningCatalog.workshop
        let legacy = legacyWorkshop()
        let encoded = try JSONEncoder().encode(legacy)
        let restored = try JSONDecoder().decode(ListeningMaterial.self, from: encoded)
        let mapped = try library.currentMaterial(for: restored)
        #expect(abs(mapped.duration - current.duration) < 0.000001)
        #expect(mapped.questions == legacy.questions)
        #expect(mapped.id == legacy.id && mapped.version == legacy.version)
        let oldStudio = legacy.segments[1]
        let newStudio = try library.currentSegment(oldStudio, in: restored)
        #expect(abs(newStudio.start - current.segments[1].start) < 0.000001)
        #expect(abs(newStudio.end - current.segments[1].end) < 0.000001)
        #expect(newStudio.start != oldStudio.start)
        #expect(restored.duration == 18.010)
        #expect(restored.segments[1].start == 3.888)
        let restoredURL = try library.resource(for: restored).url
        let currentURL = try library.resource(for: current).url
        #expect(restoredURL == currentURL)
    }

    @Test func changedContentAndForeignSegmentsAreRejectedBeforePlaybackBudgetIsConsumed() throws {
        let library = try ListeningAudioLibrary.bundled()
        let original = LearningCatalog.workshop
        var changed = original.segments
        changed[1] = ListeningSegment(id: changed[1].id, start: changed[1].start, end: changed[1].end,
                                     text: "Please go to Studio Three instead.")
        let wrongText = copy(original, segments: changed)
        #expect(throws: ListeningAudioIssue.contentChanged) { try library.clip(for: wrongText) }
        #expect(throws: ListeningAudioIssue.contentChanged) { try library.clip(for: copy(original, version: 2)) }
        #expect(throws: ListeningAudioIssue.contentChanged) { try library.clip(for: copy(original, audioName: "lecture-change")) }
        #expect(throws: ListeningAudioIssue.contentChanged) { try library.clip(for: copy(original, segments: Array(original.segments.reversed()))) }
        #expect(throws: ListeningAudioIssue.contentChanged) { try library.currentSegment(changed[1], in: original) }
        let player = ListeningAudio()
        var calls = 0
        #expect(throws: ListeningAudioIssue.contentChanged) {
            try player.play(wrongText, loop: false, rate: 1, willPlay: { calls += 1 })
        }
        #expect(calls == 0)
        #expect(!player.isPlaying)
    }

    @Test func oldStrictTestKeepsSinglePlaybackDeadlineAndDraftAfterAudioReplacement() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let test = ListeningTest(material: legacyWorkshop(), rules: LearningCatalog.listeningTests[0].rules)
        var state = LearningState()
        let id = state.startListeningTest(test, at: date)
        let answer = LearningAnswer.choice("Studio Five")
        try state.saveListeningDraft(answer, questionID: "workshop-studio", runID: id, at: date)
        try state.applyListeningSupport(.play, runID: id, at: date)
        let bytes = try JSONEncoder().encode(state)
        var restored = try JSONDecoder().decode(LearningState.self, from: bytes)
        let run = try #require(restored.activeListeningTest)
        let library = try ListeningAudioLibrary.bundled()
        _ = try library.currentMaterial(for: run.material)
        _ = try library.currentSegment(run.material.segments[1], in: run.material)
        #expect(run.id == id)
        #expect(run.material.duration == 18.010)
        #expect(run.deadline == date.addingTimeInterval(120))
        #expect(run.draftAnswers["workshop-studio"] == answer)
        #expect(run.assistance.playCount == 1)
        #expect(throws: LearningIssue.self) { try restored.applyListeningSupport(.play, runID: id, at: date) }
        #expect(restored.activeListeningTest?.assistance.playCount == 1)
    }

    @Test func invalidTimelineAndMissingAssetsFailExplicitly() throws {
        let library = try ListeningAudioLibrary.bundled()
        let bytes = try JSONEncoder().encode(library.manifest)
        let missing = try ListeningAudioLibrary(manifestData: bytes, resource: { _ in nil })
        #expect(throws: ListeningAudioIssue.missingClip) { try missing.resource(for: LearningCatalog.workshop) }
        var object = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        var clips = try #require(object["clips"] as? [[String: Any]])
        var segments = try #require(clips[0]["segments"] as? [[String: Any]])
        segments[0]["end"] = 999
        clips[0]["segments"] = segments
        object["clips"] = clips
        let malformed = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: ListeningAudioIssue.invalidManifest) {
            try ListeningAudioLibrary(manifestData: malformed, resource: { _ in nil })
        }
    }

    private func legacyWorkshop() -> ListeningMaterial {
        let current = LearningCatalog.workshop
        let bounds = [(0.0, 3.688), (3.888, 9.893), (10.093, 13.309), (13.509, 17.810)]
        let segments = zip(current.segments, bounds).map { segment, bounds in
            ListeningSegment(id: segment.id, start: bounds.0, end: bounds.1, text: segment.text)
        }
        return copy(current, duration: 18.010, segments: segments)
    }

    private func copy(_ material: ListeningMaterial, version: Int? = nil, audioName: String? = nil,
                      duration: TimeInterval? = nil, segments: [ListeningSegment]? = nil) -> ListeningMaterial {
        ListeningMaterial(id: material.id, version: version ?? material.version, title: material.title,
                          subtitle: material.subtitle, audioName: audioName ?? material.audioName,
                          duration: duration ?? material.duration, segments: segments ?? material.segments,
                          questions: material.questions)
    }
}
