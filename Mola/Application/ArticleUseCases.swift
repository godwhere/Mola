import CryptoKit
import Foundation

@MainActor
enum ArticleUseCases {
    @discardableResult
    static func open(_ article: ArticleContent, rereadID: UUID? = nil, in store: StudyStore, date: Date = .now) throws -> ArticleProgress {
        if let existing = store.state.articles.progress(for: article, rereadID: rereadID) {
            guard existing.article == article else { throw ArticleError.invalidRecord }
            return existing
        }
        guard rereadID == nil else { throw ArticleError.invalidRecord }
        try article.validateForRestore()
        let progress = ArticleProgress(id: progressID(for: article), profileID: store.state.profile.id, article: article,
                                       startedAt: date, updatedAt: date)
        try store.update { $0.articles.progress.append(progress) }
        return progress
    }

    static func startReread(_ article: ArticleContent, in store: StudyStore, date: Date = .now) throws -> UUID {
        guard let original = store.state.articles.progress(for: article),
              original.article == article, let firstCompletion = original.completedAt else { throw ArticleError.invalidRecord }
        if let active = store.state.articles.rereads.filter({ $0.article.key == article.key && $0.completedAt == nil })
            .max(by: { $0.updatedAt < $1.updatedAt }) {
            return active.id
        }
        let start = max(date, firstCompletion)
        let reread = ArticleProgress(id: UUID(), profileID: store.state.profile.id, article: article,
                                     startedAt: start, updatedAt: start)
        try store.update { $0.articles.rereads.append(reread) }
        return reread.id
    }

    private static func progressID(for article: ArticleContent) -> UUID {
        var bytes = Array(SHA256.hash(data: Data("MOLA-ARTICLE-PROGRESS-1:\(article.key)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    static func move(to paragraphIndex: Int, article: ArticleContent, rereadID: UUID? = nil,
                     in store: StudyStore, date: Date = .now) throws {
        guard article.paragraphs.indices.contains(paragraphIndex) else { throw ArticleError.invalidSelection }
        let progress = try open(article, rereadID: rereadID, in: store, date: date)
        guard progress.paragraphIndex != paragraphIndex else { return }
        try store.update { state in
            try editProgress(progress.id, rereadID: rereadID, in: &state.articles) { item in
                item.paragraphIndex = paragraphIndex
                item.updatedAt = max(item.updatedAt, date)
            }
        }
    }

    static func answer(questionID: String, option: Int, article: ArticleContent, rereadID: UUID? = nil,
                       in store: StudyStore, date: Date = .now) throws {
        guard let question = article.questions.first(where: { $0.id == questionID }), question.options.indices.contains(option)
        else { throw ArticleError.invalidSelection }
        let progress = try open(article, rereadID: rereadID, in: store, date: date)
        try store.update { state in
            try editProgress(progress.id, rereadID: rereadID, in: &state.articles) { item in
                item.answers[questionID] = option
                item.revealedQuestionIDs.insert(questionID)
                item.updatedAt = max(item.updatedAt, date)
            }
        }
    }

    static func completeReading(_ article: ArticleContent, rereadID: UUID? = nil, in store: StudyStore, date: Date = .now) throws {
        let progress = try open(article, rereadID: rereadID, in: store, date: date)
        guard progress.completedAt == nil else { return }
        let completedAt = max(progress.updatedAt, date)
        try store.update { state in
            try editProgress(progress.id, rereadID: rereadID, in: &state.articles) { item in
                item.completedAt = completedAt
                item.updatedAt = completedAt
            }
            guard !state.activity.contains(where: { $0.id == progress.id }) else { return }
            let completion = rereadID == nil ? "阅读完成" : "重读完成"
            state.activity.append(StudyActivity(id: progress.id, kind: .articleReading, title: article.title,
                                                detail: "\(completion) · \(article.difficulty.rawValue) · \(article.wordCount) 词",
                                                date: completedAt, context: .foundation))
        }
    }

    private static func editProgress(_ id: UUID, rereadID: UUID?, in state: inout ArticleState,
                                     _ change: (inout ArticleProgress) -> Void) throws {
        let field = rereadID == nil ? \ArticleState.progress : \ArticleState.rereads
        guard let index = state[keyPath: field].firstIndex(where: { $0.id == id }) else { throw ArticleError.invalidRecord }
        change(&state[keyPath: field][index])
    }

    static func savedItem(for expression: ArticleExpression, article: ArticleContent, in store: StudyStore) -> StudyExpression? {
        if let id = expression.vocabularyEntryID, VocabularyCatalog.entry(id: id) != nil {
            return store.state.learning.expressions.first { $0.favoriteTarget == .word(id) }
        }
        guard let progress = store.state.articles.progress(for: article) else { return nil }
        return store.state.learning.expressions.first {
            $0.sourceActivityID == progress.id && $0.text.caseInsensitiveCompare(expression.text) == .orderedSame
        }
    }

    @discardableResult
    static func save(_ expression: ArticleExpression, article: ArticleContent, in store: StudyStore, date: Date = .now) throws -> Bool {
        guard article.expressions.contains(expression) else { throw ArticleError.invalidSelection }
        if let entryID = expression.vocabularyEntryID, let entry = VocabularyCatalog.entry(id: entryID) {
            return try FavoriteUseCases.save([.word(entry, at: date)], in: store) > 0
        }
        let progress = try open(article, in: store, date: date)
        let existed = savedItem(for: expression, article: article, in: store) != nil
        try saveStudyExpression(in: store, text: expression.text, note: expression.note,
                                sourceTitle: article.title, sourceActivityID: progress.id, date: date)
        return !existed
    }

    static func beginRecording(
        article: ArticleContent, paragraphID: String?, previousRecordingID: UUID? = nil,
        in store: StudyStore, id: UUID = UUID(), date: Date = .now
    ) throws -> ArticleRecordingSession {
        guard store.state.articles.pendingRecording == nil else { throw SpeakingAudioError.invalidRecordingState }
        try article.validateForRestore()
        guard paragraphID.map({ id in article.paragraphs.contains { $0.id == id } }) ?? true else { throw ArticleError.invalidSelection }
        if let previousRecordingID {
            guard let previous = store.state.articles.recordings.first(where: { $0.id == previousRecordingID }),
                  previous.article == article, previous.paragraphID == paragraphID else { throw ArticleError.invalidSelection }
        }
        let session = ArticleRecordingSession(id: id, profileID: store.state.profile.id, article: article,
                                              paragraphID: paragraphID, previousRecordingID: previousRecordingID,
                                              startedAt: date, interruption: nil)
        try store.update { $0.articles.pendingRecording = session }
        return session
    }

    @discardableResult
    static func finalizeRecording(
        _ id: UUID, completion: ArticleRecordingCompletion, interruption: ArticleRecordingInterruption? = nil,
        in store: StudyStore, date: Date = .now
    ) throws -> ArticleRecording {
        if let saved = store.state.articles.recordings.first(where: { $0.id == id }) { return saved }
        guard var session = store.state.articles.pendingRecording, session.id == id,
              session.profileID == store.state.profile.id else { throw SpeakingAudioError.mismatchedRecording }
        guard completion != .interrupted || interruption != nil || session.interruption != nil else { throw ArticleError.invalidRecord }
        if let interruption, session.interruption == nil {
            session.interruption = interruption
            try store.update { $0.articles.pendingRecording = session }
        }
        let metadata = try ArticleMediaStore(mediaDirectory: store.mediaDirectory).finalize(session)
        let saved = ArticleRecording(id: session.id, profileID: session.profileID, article: session.article,
                                     paragraphID: session.paragraphID, previousRecordingID: session.previousRecordingID,
                                     date: date, duration: metadata.duration, sha256: metadata.sha256,
                                     completion: session.interruption == nil ? completion : .interrupted,
                                     interruption: session.interruption)
        try store.update { state in
            state.articles.recordings.append(saved)
            state.articles.pendingRecording = nil
            state.activity.append(StudyActivity(id: saved.id, kind: .articleAloud, title: saved.article.title,
                                                detail: "\(saved.scopeTitle) · \(saved.completion.title)", date: date, context: .foundation))
        }
        return saved
    }

    static func discardPendingRecording(in store: StudyStore) throws {
        guard let session = store.state.articles.pendingRecording else { return }
        try ArticleMediaStore(mediaDirectory: store.mediaDirectory).discard(session)
        try store.update { $0.articles.pendingRecording = nil }
    }

    static func saveSelfReview(_ text: String, recordingID: UUID, in store: StudyStore, date: Date = .now) throws {
        guard store.state.articles.recordings.contains(where: { $0.id == recordingID }) else { throw ArticleError.missingRecording }
        guard text.utf8.count <= 4_000 else { throw ArticleError.reviewTooLong }
        try store.update { $0.articles.selfReviews[recordingID] = ArticleSelfReview(note: text, changedAt: date) }
    }
}
