import AVFoundation
import Foundation
import Testing
@testable import Mola

@MainActor
struct ArticleTests {
    @Test func tappingWordsPreservesTheExactParagraphAndListsEachSpellingOnce() {
        let text = "‘Children’s books’, café—well‑known! A table, TABLE.\nTwo."
        let paragraph = ArticleWordText(text)
        #expect(String(paragraph.linkedText.characters) == text)
        #expect(paragraph.words == ["Children’s", "books", "café", "well‑known", "A", "table", "Two"])
        let taps = paragraph.linkedText.runs.compactMap { run in run.link.flatMap { paragraph.word(for: $0) } }
        #expect(taps == ["Children’s", "books", "café", "well‑known", "A", "table", "TABLE", "Two"])
    }

    @Test func articleLookupResolvesInflectionsAndSpellingWithoutDiscardingDistinctMeanings() {
        #expect(ArticleVocabularyLookup.entries(for: "Appears").contains { $0.text == "appear" })
        #expect(ArticleVocabularyLookup.entries(for: "went").contains { $0.text == "go" })
        #expect(ArticleVocabularyLookup.entries(for: "children’s").contains { $0.text == "child" })
        #expect(ArticleVocabularyLookup.entries(for: "neighbors").contains { $0.text == "neighbour" })
        #expect(ArticleVocabularyLookup.entries(for: "café").contains { $0.text.lowercased() == "cafe" })
        let left = ArticleVocabularyLookup.entries(for: "left").map(\.text)
        #expect(left.first == "left" && left.contains("leave"))
        #expect(ArticleVocabularyLookup.entries(for: "qzxvqnotaword").isEmpty)
    }

    @Test func originalCatalogHasCompleteGradedArticlesAndValidReferences() throws {
        let articles = ArticleCatalog.articles
        #expect(articles.count == 6)
        #expect(Set(articles.map(\.id)).count == 6)
        #expect(Set(articles.map(\.topic)) == Set(ArticleTopic.allCases))
        for difficulty in ArticleDifficulty.allCases {
            #expect(articles.filter { $0.difficulty == difficulty }.count == 2)
        }
        for article in articles {
            try article.validateForRestore()
            #expect((120...350).contains(article.wordCount))
            #expect(article.paragraphs.count == 3)
            #expect((2...3).contains(article.questions.count))
            #expect(article.grammarLinks.allSatisfy { GrammarCatalog.lesson(id: $0.lessonID) != nil })
            #expect(article.expressions.allSatisfy { expression in
                expression.vocabularyEntryID.map { VocabularyCatalog.entry(id: $0) != nil } ?? true
            })
        }
        #expect(ArticleFilters(difficulty: .a2, topic: nil, length: .short).matches(ArticleCatalog.sharedTable))
        #expect(!ArticleFilters(difficulty: .b2, topic: nil, length: .long).matches(ArticleCatalog.sharedTable))
        #expect(ArticleFilters(difficulty: .b2, topic: .environment, length: .long).matches(ArticleCatalog.coolerStreet))
    }

    @Test func readingRestoresParagraphAndAnswersWithoutCompletingOnOpen() throws {
        let fixture = try ArticleTestStorage()
        defer { fixture.remove() }
        let article = ArticleCatalog.sharedTable
        let opened = try ArticleUseCases.open(article, in: fixture.store)
        #expect(try ArticleUseCases.open(article, in: fixture.store).id == opened.id)
        #expect(fixture.store.state.activity.isEmpty)
        #expect(fixture.store.state.articles.progress(for: article)?.completedAt == nil)
        try ArticleUseCases.move(to: 2, article: article, in: fixture.store)
        let question = try #require(article.questions.first)
        try ArticleUseCases.answer(questionID: question.id, option: question.correctIndex, article: article, in: fixture.store)
        let reopened = try StudyStore(repository: fixture.repository, files: fixture.files)
        #expect(reopened.state.articles.progress(for: article)?.paragraphIndex == 2)
        #expect(reopened.state.articles.progress(for: article)?.answers[question.id] == question.correctIndex)
        #expect(reopened.state.activity.isEmpty)
        try ArticleUseCases.completeReading(article, in: reopened)
        try ArticleUseCases.completeReading(article, in: reopened)
        #expect(reopened.state.activity.count == 1)
        #expect(reopened.state.activity.first?.kind == .articleReading)
        #expect(reopened.state.activity.first?.context == .foundation)
        #expect(reopened.state.activity.first?.id == opened.id)
        #expect(!reopened.state.articles.hasCompletedAloud(article))
        try reopened.state.articles.validateForRestore(profileID: reopened.state.profile.id)
    }

    @Test func scopeCompletionRequiresExplicitCompletionOfAllParagraphsOrWholeArticle() throws {
        let fixture = try ArticleTestStorage()
        defer { fixture.remove() }
        let article = ArticleCatalog.sharedTable
        let first = try record(article, paragraphID: article.paragraphs[0].id, completion: .completed, in: fixture.store)
        #expect(!first.isWholeArticleCompleted)
        #expect(!fixture.store.state.articles.hasCompletedAloud(article))
        _ = try record(article, paragraphID: nil, completion: .incomplete, in: fixture.store)
        _ = try record(article, paragraphID: nil, completion: .completed, interruption: .background, in: fixture.store)
        #expect(!fixture.store.state.articles.hasCompletedAloud(article))
        _ = try record(article, paragraphID: article.paragraphs[1].id, completion: .completed, in: fixture.store)
        #expect(!fixture.store.state.articles.hasCompletedAloud(article))
        _ = try record(article, paragraphID: article.paragraphs[2].id, completion: .completed, in: fixture.store)
        #expect(fixture.store.state.articles.hasCompletedAloud(article))
        #expect(fixture.store.state.articles.progress(for: article)?.completedAt == nil)
        #expect(fixture.store.state.activity.allSatisfy { $0.kind == .articleAloud && $0.context == .foundation })
        let other = try record(ArticleCatalog.twentyMinutes, paragraphID: nil, completion: .completed, in: fixture.store)
        #expect(other.isWholeArticleCompleted)
        #expect(fixture.store.state.articles.hasCompletedAloud(ArticleCatalog.twentyMinutes))
        try fixture.store.state.articles.validateForRestore(profileID: fixture.store.state.profile.id)
    }

    @Test func twoDevicesOpeningTheSameArticleCreateTheSameProgressIdentity() throws {
        let first = try ArticleTestStorage()
        let second = try ArticleTestStorage()
        defer { first.remove(); second.remove() }
        let profileID = first.store.state.profile.id
        try second.store.update { $0.profile.id = profileID }
        let article = ArticleCatalog.sharedTable
        let firstProgress = try ArticleUseCases.open(article, in: first.store, date: Date(timeIntervalSince1970: 100))
        let secondProgress = try ArticleUseCases.open(article, in: second.store, date: Date(timeIntervalSince1970: 500))
        #expect(firstProgress.id == secondProgress.id)
        #expect(firstProgress.profileID == secondProgress.profileID)
        #expect(firstProgress.startedAt != secondProgress.startedAt)
        let otherProgress = try ArticleUseCases.open(ArticleCatalog.twentyMinutes, in: second.store)
        #expect(otherProgress.id != firstProgress.id)
        try first.store.state.articles.validateForRestore(profileID: profileID)
        try second.store.state.articles.validateForRestore(profileID: profileID)
    }

    @Test func recordingLineageSurvivesReorderingAndDeletedPredecessorsButRejectsCycles() throws {
        let fixture = try ArticleTestStorage()
        defer { fixture.remove() }
        let store = fixture.store
        let article = ArticleCatalog.sharedTable
        let first = try record(article, paragraphID: nil, completion: .incomplete, in: store)
        let second = try record(article, paragraphID: nil, completion: .incomplete, previous: first.id, in: store)
        let third = try record(article, paragraphID: nil, completion: .completed, previous: second.id, in: store)
        for order in [[first, second, third], [first, third, second], [second, first, third],
                      [second, third, first], [third, first, second], [third, second, first]] {
            var reordered = store.state.articles
            reordered.recordings = order
            try reordered.validateForRestore(profileID: store.state.profile.id)
        }

        var deleted = store.state.articles
        deleted.recordings.removeAll { $0.id == first.id }
        try deleted.validateForRestore(profileID: store.state.profile.id)
        #expect(deleted.hasCompletedAloud(article))
        deleted.pendingRecording = ArticleRecordingSession(id: UUID(), profileID: store.state.profile.id, article: article,
                                                            paragraphID: nil, previousRecordingID: first.id,
                                                            startedAt: .now, interruption: nil)
        try deleted.validateForRestore(profileID: store.state.profile.id)

        var cycle = store.state.articles
        cycle.recordings = [replacingPrevious(of: first, with: third.id), second, third]
        #expect(throws: ArticleError.invalidRecord) { try cycle.validateForRestore(profileID: store.state.profile.id) }
        cycle.recordings = [first, second, replacingPrevious(of: third, with: third.id)]
        #expect(throws: ArticleError.invalidRecord) { try cycle.validateForRestore(profileID: store.state.profile.id) }

        let other = try record(ArticleCatalog.twentyMinutes, paragraphID: nil, completion: .completed, in: store)
        var wrongArticle = store.state.articles
        wrongArticle.recordings = [first, second, replacingPrevious(of: third, with: other.id), other]
        #expect(throws: ArticleError.invalidRecord) { try wrongArticle.validateForRestore(profileID: store.state.profile.id) }
    }

    @Test func rerecordKeepsOriginalAndSelfReviewIsSeparate() throws {
        let fixture = try ArticleTestStorage()
        defer { fixture.remove() }
        let article = ArticleCatalog.sharedTable
        let first = try record(article, paragraphID: nil, completion: .incomplete, in: fixture.store)
        try ArticleUseCases.saveSelfReview("下次把句末读清楚。", recordingID: first.id, in: fixture.store)
        let second = try record(article, paragraphID: nil, completion: .completed, previous: first.id, in: fixture.store)
        #expect(fixture.store.state.articles.recordings.first == first)
        #expect(second.previousRecordingID == first.id)
        #expect(fixture.store.state.articles.selfReviews[first.id]?.note == "下次把句末读清楚。")
        #expect(fixture.store.state.articles.selfReviews[second.id] == nil)
        var reordered = fixture.store.state.articles
        reordered.recordings.reverse()
        try reordered.validateForRestore(profileID: fixture.store.state.profile.id)
        #expect(try ArticleUseCases.finalizeRecording(second.id, completion: .completed, in: fixture.store) == second)
        #expect(fixture.store.state.articles.recordings.count == 2)
        #expect(throws: ArticleError.invalidSelection) {
            try ArticleUseCases.beginRecording(article: article, paragraphID: article.paragraphs[0].id,
                                               previousRecordingID: first.id, in: fixture.store)
        }
        #expect(throws: ArticleError.reviewTooLong) {
            try ArticleUseCases.saveSelfReview(String(repeating: "a", count: 4_001), recordingID: first.id, in: fixture.store)
        }
    }

    @Test func interruptedFinalizationRetainsJournalAndRecoversMovedAudioOnce() throws {
        let fixture = try ArticleTestStorage()
        defer { fixture.remove() }
        let store = fixture.store
        let media = ArticleMediaStore(mediaDirectory: store.mediaDirectory)
        let session = try ArticleUseCases.beginRecording(article: ArticleCatalog.sharedTable, paragraphID: nil, in: store)
        try writeAudio(at: media.stagingURL(for: session))
        fixture.repository.failWrites = true
        #expect(throws: ArticleFixtureError.write) {
            try ArticleUseCases.finalizeRecording(session.id, completion: .completed, in: store)
        }
        #expect(store.state.articles.pendingRecording?.id == session.id)
        #expect(store.state.articles.recordings.isEmpty)
        #expect(FileManager.default.fileExists(atPath: store.mediaDirectory.appendingPathComponent(session.finalRelativePath).path))
        fixture.repository.failWrites = false
        let saved = try ArticleUseCases.finalizeRecording(session.id, completion: .interrupted, interruption: .appRestarted, in: store)
        #expect(saved.completion == .interrupted)
        #expect(saved.interruption == .appRestarted)
        #expect(!store.state.articles.hasCompletedAloud(session.article))
        #expect(store.state.articles.pendingRecording == nil)
        _ = try media.playbackURL(for: saved)
        try store.state.articles.validateForRestore(profileID: store.state.profile.id)
    }

    @Test func invalidMediaCannotBecomeCompletedRecording() throws {
        let fixture = try ArticleTestStorage()
        defer { fixture.remove() }
        let store = fixture.store
        let media = ArticleMediaStore(mediaDirectory: store.mediaDirectory)
        let session = try ArticleUseCases.beginRecording(article: ArticleCatalog.sharedTable,
                                                        paragraphID: ArticleCatalog.sharedTable.paragraphs[0].id, in: store)
        let url = try media.stagingURL(for: session)
        try Data("not audio".utf8).write(to: url)
        #expect(throws: SpeakingAudioError.noValidAudio) {
            try ArticleUseCases.finalizeRecording(session.id, completion: .completed, in: store)
        }
        #expect(store.state.articles.recordings.isEmpty)
        #expect(store.state.articles.pendingRecording != nil)
        try ArticleUseCases.discardPendingRecording(in: store)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(store.state.articles.pendingRecording == nil)
    }

    @Test func backupWithoutAudioPreservesRecordsAndOmissionsAcrossSubsequentExports() throws {
        let fixture = try ArticleTestStorage()
        defer { fixture.remove() }
        let recording = try record(ArticleCatalog.sharedTable, paragraphID: nil, completion: .completed, in: fixture.store)
        try ArticleUseCases.saveSelfReview("保留这一版", recordingID: recording.id, in: fixture.store)
        _ = try ArticleUseCases.beginRecording(article: ArticleCatalog.twentyMinutes, paragraphID: nil, in: fixture.store)
        var backup = fixture.store.state.articles
        #expect(backup.requiredMediaPaths == [recording.relativeAudioPath])
        backup.prepareBackup(includeAudio: false)
        #expect(backup.pendingRecording == nil)
        #expect(backup.requiredMediaPaths.isEmpty)
        #expect(backup.omittedRecordingIDs == [recording.id])
        #expect(backup.recordings == [recording])
        #expect(backup.selfReviews[recording.id]?.note == "保留这一版")
        backup.prepareBackup(includeAudio: true)
        #expect(backup.requiredMediaPaths.isEmpty)
        let restored = try JSONDecoder().decode(ArticleState.self, from: JSONEncoder().encode(backup))
        try restored.validateForRestore(profileID: fixture.store.state.profile.id)
        #expect(restored.omittedRecordingIDs == [recording.id])
        #expect(restored.hasCompletedAloud(recording.article))
        let empty = try JSONDecoder().decode(ArticleState.self, from: Data("{}".utf8))
        #expect(empty.recordings.isEmpty && empty.selfReviews.isEmpty && empty.omittedRecordingIDs.isEmpty)
    }

    @Test func restoreRejectsCrossProfileInvalidReferencesAndTamperedMetadata() throws {
        let fixture = try ArticleTestStorage()
        defer { fixture.remove() }
        let store = fixture.store
        let article = ArticleCatalog.sharedTable
        _ = try ArticleUseCases.open(article, in: store)
        let original = try record(article, paragraphID: nil, completion: .completed, in: store)
        #expect(throws: ArticleError.invalidRecord) { try store.state.articles.validateForRestore(profileID: UUID()) }
        var invalid = store.state.articles
        invalid.progress[0].paragraphIndex = 99
        #expect(throws: ArticleError.invalidRecord) { try invalid.validateForRestore(profileID: store.state.profile.id) }
        invalid = store.state.articles
        invalid.progress[0].answers["unknown"] = 0
        #expect(throws: ArticleError.invalidRecord) { try invalid.validateForRestore(profileID: store.state.profile.id) }
        invalid = store.state.articles
        invalid.selfReviews[UUID()] = ArticleSelfReview(note: "no source", changedAt: .now)
        #expect(throws: ArticleError.invalidRecord) { try invalid.validateForRestore(profileID: store.state.profile.id) }
        invalid = store.state.articles
        invalid.omittedRecordingIDs.insert(UUID())
        #expect(throws: ArticleError.invalidRecord) { try invalid.validateForRestore(profileID: store.state.profile.id) }
        invalid = store.state.articles
        invalid.recordings = [ArticleRecording(id: original.id, profileID: original.profileID, article: original.article,
                                               paragraphID: nil, previousRecordingID: nil, date: original.date,
                                               duration: original.duration, sha256: "bad", completion: .completed, interruption: nil)]
        #expect(throws: ArticleError.invalidRecord) { try invalid.validateForRestore(profileID: store.state.profile.id) }
    }

    @Test func articleWordsAndExpressionsAreBookmarkedWithoutEnrollingWords() throws {
        let fixture = try ArticleTestStorage()
        defer { fixture.remove() }
        let article = ArticleCatalog.sharedTable
        let word = try #require(article.expressions.first { $0.vocabularyEntryID != nil })
        #expect(try ArticleUseCases.save(word, article: article, in: fixture.store))
        #expect(try !ArticleUseCases.save(word, article: article, in: fixture.store))
        #expect(fixture.store.state.learning.expressions.first?.favoriteTarget == word.vocabularyEntryID.map(FavoriteTarget.word))
        #expect(fixture.store.state.vocabulary.memories.isEmpty)
        let phrase = try #require(article.expressions.first { $0.vocabularyEntryID == nil })
        #expect(try ArticleUseCases.save(phrase, article: article, in: fixture.store))
        #expect(try !ArticleUseCases.save(phrase, article: article, in: fixture.store))
        #expect(fixture.store.state.learning.expressions.filter { $0.kind == .expression }.map(\.text) == [phrase.text])
    }

    private func record(_ article: ArticleContent, paragraphID: String?, completion: ArticleRecordingCompletion,
                        interruption: ArticleRecordingInterruption? = nil, previous: UUID? = nil,
                        in store: StudyStore) throws -> ArticleRecording {
        let session = try ArticleUseCases.beginRecording(article: article, paragraphID: paragraphID,
                                                        previousRecordingID: previous, in: store)
        try writeAudio(at: ArticleMediaStore(mediaDirectory: store.mediaDirectory).stagingURL(for: session))
        return try ArticleUseCases.finalizeRecording(session.id, completion: completion, interruption: interruption, in: store)
    }

    private func replacingPrevious(of recording: ArticleRecording, with id: UUID) -> ArticleRecording {
        ArticleRecording(id: recording.id, profileID: recording.profileID, article: recording.article,
                         paragraphID: recording.paragraphID, previousRecordingID: id, date: recording.date,
                         duration: recording.duration, sha256: recording.sha256, completion: recording.completion,
                         interruption: recording.interruption)
    }

    private func writeAudio(at url: URL) throws {
        let rate = 44_100.0
        let frames: AVAudioFrameCount = 22_050
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let channel = try #require(buffer.floatChannelData?.pointee)
        for index in 0..<Int(frames) { channel[index] = 0.1 * Float(sin(2 * .pi * 440 * Double(index) / rate)) }
        let writer = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                                                              AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                                                              AVEncoderBitRateKey: 96_000])
        try writer.write(from: buffer)
    }
}

private enum ArticleFixtureError: Error, Equatable { case write }

@MainActor
private final class ArticleTestRepository: StudyRepository {
    var failWrites = false
    private var value = StoredStudy(state: StudyState())
    func load() throws -> StoredStudy { value }
    func save(_ state: StudyState, mediaTransactionID: UUID?) throws {
        if failWrites { throw ArticleFixtureError.write }
        value = StoredStudy(state: state, mediaTransactionID: mediaTransactionID)
    }
}

@MainActor
private struct ArticleTestStorage {
    let directory: URL
    let repository = ArticleTestRepository()
    let files: StudyMediaFiles
    let store: StudyStore
    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("Mola-Article-\(UUID())", isDirectory: true)
        files = try StudyMediaFiles(root: directory, cacheDirectory: directory.appendingPathComponent("Cache"))
        store = try StudyStore(repository: repository, files: files)
    }
    func remove() {
        do { try FileManager.default.removeItem(at: directory) }
        catch { Issue.record(error) }
    }
}
