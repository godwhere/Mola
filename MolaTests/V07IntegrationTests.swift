import AVFoundation
import Foundation
import Testing
@testable import Mola

@MainActor
struct V07IntegrationTests {
    @Test func oldWordAndTypedFavoritesSurviveReopenIndependentlyOfLearning() throws {
        let fixture = try V07Storage()
        defer { fixture.remove() }
        let store = try fixture.open()
        let entry = try #require(VocabularyCatalog.entry(id: "read"))
        let usage = try #require(entry.lexical?.usages.last)
        let article = try #require(ArticleCatalog.articles.first)
        let serialized = StudyExpression(id: UUID(), text: entry.text, note: entry.meaning,
                                        sourceTitle: StudyExpression.legacyWordPrefix + entry.id,
                                        sourceActivityID: nil, createdAt: .now)
        let legacy = try JSONDecoder().decode(StudyExpression.self, from: JSONEncoder().encode(serialized))
        let missed = StudyExpression(id: UUID(), text: "Missed quiz answer", note: "", sourceTitle: VocabularyCatalog.groups[0].source,
                                     sourceActivityID: UUID(), createdAt: .now)
        try store.update { $0.learning.expressions.append(contentsOf: [legacy, missed]) }
        #expect(try FavoriteUseCases.save([.word(entry), .usage(usage, of: entry), .article(article), .article(article)], in: store) == 2)
        try saveStudyExpression(in: store, text: entry.text, sourceTitle: "个人手动收藏")
        let reopened = try fixture.open()
        #expect(Set(FavoriteUseCases.items(in: reopened).map(\.kind)) == [.word, .usage, .article, .expression])
        #expect(reopened.state.learning.reviewCards.isEmpty && reopened.state.vocabulary.memories.isEmpty)
        #expect(reopened.state.articles.progress.isEmpty)
        #expect(!FavoriteUseCases.items(in: reopened).contains(where: { $0.id == missed.id }))
        try FavoriteUseCases.toggle(.word(entry), in: reopened)
        #expect(!FavoriteUseCases.contains(.word(entry.id), in: reopened))
        #expect(FavoriteUseCases.contains(.usage(entryID: entry.id, usageID: usage.id), in: reopened))
        #expect(try FavoriteUseCases.items(in: fixture.open()).count == 3)
    }

    @Test func oldSnapshotDefaultsNewModulesAndKeepsOriginalRecords() throws {
        let old = StudyState()
        let data = try JSONEncoder().encode(old)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "grammar")
        object.removeValue(forKey: "articles")
        object["vocabulary"] = ["runs": []]
        let decoded = try JSONDecoder().decode(StudyState.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.profile.id == old.profile.id)
        #expect(decoded.grammar.runs.isEmpty)
        #expect(decoded.articles.progress.isEmpty)
        #expect(decoded.vocabulary.memories.isEmpty)
        try decoded.validateForRestore()
    }

    @Test func modelBookmarksRestoreTheirExactTasksWithoutCopyingAnswers() throws {
        let fixture = try V07Storage()
        defer { fixture.remove() }
        let store = try fixture.open()
        let task = try #require(WritingCatalog.tasks.first)
        let spoken = try #require(SpeakingCatalog.shortTasks.first)
        let essay = StudyExpression.writingModel(task)
        let answer = StudyExpression.speakingModel(spoken.cue, kind: spoken.kind)
        #expect(try FavoriteUseCases.save([essay, answer, essay], in: store) == 2)
        let reopened = try fixture.open()
        let items = FavoriteUseCases.items(in: reopened)
        #expect(items.count == 2 && items.allSatisfy { $0.kind == .model })
        #expect(Set(items.map(\.note)) == [task.taskLabel, "口语 · " + spoken.kind.title])
        #expect(FavoriteUseCases.contains(.writingModel(id: task.id, version: task.version), in: reopened))
        #expect(FavoriteUseCases.contains(.speakingModel(id: spoken.id, version: spoken.cue.version, kind: spoken.kind), in: reopened))
        #expect(SpeakingCatalog.task(id: spoken.id, version: spoken.cue.version + 1, kind: spoken.kind) == nil)
        try FavoriteUseCases.remove(answer, in: reopened)
        #expect(try FavoriteUseCases.items(in: fixture.open()).map(\.favoriteTarget) == [essay.favoriteTarget])
    }

    @Test func learningProgressSurvivesDiskAndBackupAndSyncProjection() throws {
        let fixture = try V07Storage()
        defer { fixture.remove() }
        let store = try fixture.open()
        let now = Date()
        let opened = try VocabularyUseCases.openDaily(in: store, at: now)
        let sessionID = try #require(opened)
        let card = try #require(store.state.vocabulary.activeSession?.currentCard)
        try VocabularyUseCases.startRecall(sessionID: sessionID, cardID: card.id, in: store)
        try VocabularyUseCases.selectDaily(try #require(card.entry.lexical?.exercise.answerID),
                                          sessionID: sessionID, cardID: card.id, in: store)
        try VocabularyUseCases.revealDaily(sessionID: sessionID, cardID: card.id, in: store)
        try VocabularyUseCases.rateDaily(.remembered, sessionID: sessionID, cardID: card.id, in: store, at: now)

        let grammarID = try GrammarUseCases.openShort(in: store, at: now)
        try store.update { state in
            try state.grammar.beginExercises(runID: grammarID)
            let question = try #require(state.grammar.run(id: grammarID)?.currentQuestion)
            try state.grammar.useSupport(questionID: question.id, runID: grammarID, explanation: false)
            try state.grammar.select(question.correctOptionID, questionID: question.id, runID: grammarID)
            _ = try state.grammar.submitAnswer(questionID: question.id, runID: grammarID, at: now)
        }
        let reviewedLesson = GrammarCatalog.lessons[1]
        let fullID = try GrammarUseCases.open(reviewedLesson, in: store, at: now)
        try store.update { state in
            try state.grammar.beginExercises(runID: fullID)
            while state.grammar.run(id: fullID)?.stage == .questions,
                  let question = state.grammar.run(id: fullID)?.currentQuestion {
                try state.grammar.useSupport(questionID: question.id, runID: fullID, explanation: false)
                try state.grammar.select(question.correctOptionID, questionID: question.id, runID: fullID)
                _ = try state.grammar.submitAnswer(questionID: question.id, runID: fullID, at: now)
                try state.grammar.advance(questionID: question.id, runID: fullID)
            }
        }
        try GrammarUseCases.finish(runID: fullID, in: store, at: now)
        let article = try #require(ArticleCatalog.articles.first)
        try FavoriteUseCases.save([.article(article), .word(card.entry)], in: store)
        try ArticleUseCases.move(to: 1, article: article, in: store, date: now)
        try ArticleUseCases.completeReading(article, in: store, date: now)
        try ArticleUseCases.completeReading(article, in: store, date: now)
        #expect(store.state.activity.filter { $0.kind == .articleReading }.count == 1)

        let reopened = try fixture.open()
        try reopened.state.validateForRestore()
        #expect(reopened.state.vocabulary.activeSession?.id == sessionID)
        #expect(reopened.state.vocabulary.memories[card.entry.id]?.dueAt == store.state.vocabulary.memories[card.entry.id]?.dueAt)
        #expect(reopened.state.grammar.activeShortRun?.responses.first?.assisted == true)
        #expect(reopened.state.articles.progress.first?.paragraphIndex == 1)

        let export = try MolaBackupFile.write(reopened.state, includeRecordings: false, mediaDirectory: reopened.mediaDirectory)
        defer { export.discard() }
        let preview = try MolaBackupFile.prepareRestore(from: export.url, beside: reopened.mediaDirectory)
        defer { preview.discard() }
        #expect(preview.state.grammar.activeShortRun?.id == grammarID)
        #expect(preview.state.articles.progress.first?.completedAt != nil)
        #expect(preview.state.vocabulary.reviewLog.count == 1)
        let favorites = Set(preview.state.learning.expressions.compactMap(\.favoriteTarget))
        #expect(favorites == [.article(id: article.id, version: article.version), .word(card.entry.id)])

        let owner = UUID()
        let rebound = try ManagedStudyProjection.rebind(preview.state, to: owner)
        for selection in [ManagedSyncSelection(), ManagedSyncSelection(records: true, drafts: false, expressions: false)] {
            let projected = try ManagedStudyProjection.capture(rebound, accountID: owner, selection: selection)
            var archive = ManagedSyncArchive(accountID: owner)
            archive.selection = selection
            for (index, record) in projected.values.enumerated() {
                #expect(try record.payload.stableData().count < 65_536)
                archive.baseline[record.key] = ManagedRemoteRecord(seq: index + 1, entityType: record.key.type,
                    entityID: record.key.id, serverRevision: 1, schemaVersion: 1, kind: "upsert", payload: record.payload)
            }
            var empty = StudyState()
            empty.profile.id = owner
            let received = try ManagedStudyProjection.stage(archive.baseline, archive: archive, retaining: empty)
            try received.validateForRestore()
            #expect(Set(received.learning.expressions.compactMap(\.favoriteTarget)) == (selection.expressions ? favorites : []))
            #expect(received.vocabulary.memories[card.entry.id]?.profileID == owner)
            #expect(received.vocabulary.reviewLog.first?.effectiveQuality == .remembered)
            #expect(received.grammar.activeShortRun?.id == grammarID)
            #expect(received.grammar.dueCards(at: now).contains { $0.lesson.id == reviewedLesson.id })
            #expect(projected.values.contains { $0.payload["recordKind"]?.text == "grammarReviews" })
            #expect(received.articles.progress.first?.paragraphIndex == 1)
            #expect(received.activity.first?.scope == .foundation)
            #expect(projected.values.contains { $0.payload["recordKind"]?.text == "vocabularyReviewLog" && $0.key.type == "studyRevision" })
        }
    }

    @Test func articleRecordingBackupIncludesOrExplicitlyOmitsAudio() throws {
        let fixture = try V07Storage()
        defer { fixture.remove() }
        let store = try fixture.open()
        let article = try #require(ArticleCatalog.articles.first)
        let session = try ArticleUseCases.beginRecording(article: article, paragraphID: article.paragraphs[0].id, in: store)
        let path = try ArticleMediaStore(mediaDirectory: store.mediaDirectory).stagingURL(for: session)
        try writeAudio(path)
        let recording = try ArticleUseCases.finalizeRecording(session.id, completion: .incomplete, in: store)
        try ArticleUseCases.saveSelfReview("下一次留意句间停顿", recordingID: recording.id, in: store)
        #expect(store.state.activity.last?.scope == .foundation)
        #expect(store.state.articles.progress.isEmpty)
        #expect(ResourceFiles.acceptsMediaPath(recording.relativeAudioPath))
        #expect(!ResourceFiles.acceptsMediaPath("Articles/../outside.m4a"))

        for includeAudio in [false, true] {
            let export = try MolaBackupFile.write(store.state, includeRecordings: includeAudio, mediaDirectory: store.mediaDirectory)
            defer { export.discard() }
            let restored = try MolaBackupFile.prepareRestore(from: export.url, beside: store.mediaDirectory)
            defer { restored.discard() }
            #expect(restored.savedRecordings == (includeAudio ? 1 : 0))
            #expect(restored.omittedRecordings == (includeAudio ? 0 : 1))
            #expect(restored.state.articles.recordings.first == recording)
            #expect(restored.state.articles.selfReviews.count == 1)
            #expect(FileManager.default.fileExists(atPath: restored.stagedMedia.appendingPathComponent(recording.relativeAudioPath).path) == includeAudio)
        }
        let owner = UUID()
        let rebound = try ManagedStudyProjection.rebind(store.state, to: owner)
        let records = try ManagedStudyProjection.capture(rebound, accountID: owner, selection: ManagedSyncSelection(recordings: true))
        let review = try #require(records.values.first { $0.payload["recordKind"]?.text == "articlesSelfReviews" })
        #expect(review.payload["value"]?.fields != nil)
        let attachments = ManagedMedia.attachments(in: rebound, selection: ManagedSyncSelection(recordings: true))
        #expect(attachments.count == 1)
        #expect(attachments.first?.recordKey == ManagedRecordKey(type: "attempt", id: recording.id))

        let selection = ManagedSyncSelection(records: true, drafts: false, expressions: false)
        let scoped = try ManagedStudyProjection.capture(rebound, accountID: owner, selection: selection)
        var archive = ManagedSyncArchive(accountID: owner)
        archive.selection = selection
        for (index, item) in scoped.values.enumerated() {
            archive.baseline[item.key] = ManagedRemoteRecord(seq: index + 1, entityType: item.key.type,
                entityID: item.key.id, serverRevision: 1, schemaVersion: 1, kind: "upsert", payload: item.payload)
        }
        var empty = StudyState()
        empty.profile.id = owner
        let received = try ManagedStudyProjection.stage(archive.baseline, archive: archive, retaining: empty)
        try received.validateForRestore()
        #expect(received.articles.selfReviews[recording.id]?.note == "下一次留意句间停顿")
        let onlyDrafts = try ManagedStudyProjection.capture(rebound, accountID: owner,
            selection: ManagedSyncSelection(records: false, drafts: true, expressions: false))
        #expect(!onlyDrafts.values.contains { $0.payload["recordKind"]?.text == "articlesSelfReviews" })

        let key = ManagedRecordKey(type: "attempt", id: recording.id)
        archive.baseline[key] = ManagedRemoteRecord(seq: 100, entityType: key.type,
            entityID: key.id, serverRevision: 2, schemaVersion: 1, kind: "delete", payload: nil)
        let deleted = try ManagedStudyProjection.stage(archive.baseline, archive: archive, retaining: received)
        try deleted.validateForRestore()
        #expect(deleted.articles.recordings.isEmpty)
        #expect(deleted.articles.selfReviews.isEmpty)
    }

    private func writeAudio(_ url: URL) throws {
        let audio = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVNumberOfChannelsKey: 1, AVSampleRateKey: 16_000, AVEncoderBitRateKey: 32_000])
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 8_000))
        pcm.frameLength = 8_000
        let samples = try #require(pcm.floatChannelData?[0])
        for index in 0..<8_000 { samples[index] = 0.2 * sin(Float(index) * Float.pi * 0.055) }
        try audio.write(from: pcm)
    }
}

@MainActor
private struct V07Storage {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("MolaV07-\(UUID())")
    let files: StudyMediaFiles
    init() throws { files = try StudyMediaFiles(root: root, cacheDirectory: root.appendingPathComponent("Cache")) }
    func open() throws -> StudyStore {
        try StudyStore(repository: SwiftDataStudyRepository(url: root.appendingPathComponent("Study.store")), files: files)
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
}
