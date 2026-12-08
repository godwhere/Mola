import Foundation

enum ArticleDifficulty: String, Codable, CaseIterable, Identifiable, Sendable {
    case a2 = "A2", b1 = "B1", b2 = "B2"
    var id: Self { self }
}

enum ArticleTopic: String, Codable, CaseIterable, Identifiable, Sendable {
    case dailyLife, learning, campus, work, technology, environment
    var id: Self { self }
    var title: String {
        switch self {
        case .dailyLife: "生活"
        case .learning: "学习"
        case .campus: "校园"
        case .work: "工作"
        case .technology: "科技"
        case .environment: "环境"
        }
    }
}

enum ArticleLength: String, CaseIterable, Identifiable {
    case short, medium, long
    var id: Self { self }
    var name: String {
        switch self {
        case .short: "短篇"
        case .medium: "中篇"
        case .long: "长篇"
        }
    }
    private var range: ClosedRange<Int> {
        switch self {
        case .short: 120...179
        case .medium: 180...249
        case .long: 250...350
        }
    }
    var wordCountLabel: String { "\(range.lowerBound)–\(range.upperBound) 词" }
    var title: String { "\(name) · \(wordCountLabel)" }
    func matches(_ count: Int) -> Bool { range.contains(count) }
}

struct ArticleParagraph: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let text: String
    let translation: String
    let note: String
}

struct ArticleExpression: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let text: String
    let note: String
    let paragraphID: String
    let vocabularyEntryID: String?
}

struct ArticleGrammarLink: Codable, Equatable, Identifiable, Sendable {
    let lessonID: String
    let paragraphID: String
    let explanation: String
    var id: String { "\(paragraphID):\(lessonID)" }
}

struct ArticleQuestion: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let prompt: String
    let options: [String]
    let correctIndex: Int
    let evidenceParagraphID: String
    let evidence: String
    let explanation: String
}

struct ArticleContent: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let version: Int
    let title: String
    let difficulty: ArticleDifficulty
    let topic: ArticleTopic
    let paragraphs: [ArticleParagraph]
    let expressions: [ArticleExpression]
    let grammarLinks: [ArticleGrammarLink]
    let questions: [ArticleQuestion]
    let sourceName: String

    var key: String { "\(id):\(version)" }
    var wordCount: Int { paragraphs.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count } }
    var readingMinutes: Int { max(1, Int(ceil(Double(wordCount) / 100))) }
    var aloudMinutes: Int { max(1, Int(ceil(Double(wordCount) / 80))) }

    func validateForRestore() throws {
        guard !id.isEmpty, id.count <= 100, version > 0, !title.isEmpty, title.count <= 200,
              !sourceName.isEmpty, sourceName.count <= 300, (120...350).contains(wordCount),
              (2...8).contains(paragraphs.count), Set(paragraphs.map(\.id)).count == paragraphs.count,
              (2...3).contains(questions.count), Set(questions.map(\.id)).count == questions.count,
              expressions.count <= 20, Set(expressions.map(\.id)).count == expressions.count,
              !grammarLinks.isEmpty, grammarLinks.count <= 12,
              Set(grammarLinks.map(\.id)).count == grammarLinks.count else { throw ArticleError.invalidRecord }
        for paragraph in paragraphs {
            guard !paragraph.id.isEmpty, paragraph.id.count <= 100, !paragraph.text.isEmpty,
                  paragraph.text.count <= 4_000, !paragraph.translation.isEmpty,
                  paragraph.translation.count <= 2_000, !paragraph.note.isEmpty, paragraph.note.count <= 1_000
            else { throw ArticleError.invalidRecord }
        }
        for expression in expressions {
            guard !expression.id.isEmpty, expression.id.count <= 100, !expression.text.isEmpty,
                  expression.text.count <= 200, !expression.note.isEmpty, expression.note.count <= 1_000,
                  paragraphs.first(where: { $0.id == expression.paragraphID })?.text.localizedCaseInsensitiveContains(expression.text) == true,
                  expression.vocabularyEntryID.map({ !$0.isEmpty && $0.count <= 100 }) ?? true
            else { throw ArticleError.invalidRecord }
        }
        for link in grammarLinks {
            guard !link.lessonID.isEmpty, link.lessonID.count <= 100,
                  paragraphs.contains(where: { $0.id == link.paragraphID }),
                  !link.explanation.isEmpty, link.explanation.count <= 1_000 else { throw ArticleError.invalidRecord }
        }
        for question in questions {
            guard !question.id.isEmpty, question.id.count <= 100, !question.prompt.isEmpty,
                  question.prompt.count <= 500, (2...4).contains(question.options.count),
                  Set(question.options).count == question.options.count,
                  question.options.allSatisfy({ !$0.isEmpty && $0.count <= 500 }),
                  question.options.indices.contains(question.correctIndex), !question.evidence.isEmpty,
                  paragraphs.first(where: { $0.id == question.evidenceParagraphID })?.text.contains(question.evidence) == true,
                  !question.explanation.isEmpty, question.explanation.count <= 1_000
            else { throw ArticleError.invalidRecord }
        }
    }
}

struct ArticleProgress: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let profileID: UUID
    let article: ArticleContent
    let startedAt: Date
    var paragraphIndex: Int = 0
    var answers: [String: Int] = [:]
    var revealedQuestionIDs: Set<String> = []
    var completedAt: Date?
    var updatedAt: Date
}

enum ArticleRecordingCompletion: String, Codable, Sendable {
    case completed, incomplete, interrupted
    var title: String {
        switch self {
        case .completed: "已读完所选范围"
        case .incomplete: "未读完片段"
        case .interrupted: "中断片段"
        }
    }
}

enum ArticleRecordingInterruption: String, Codable, Sendable {
    case background, leftPage, audioSession, routeChanged, recordingError, appRestarted
    var title: String {
        switch self {
        case .background: "进入后台"
        case .leftPage: "离开朗读页"
        case .audioSession: "音频被中断"
        case .routeChanged: "音频设备改变"
        case .recordingError: "录音异常"
        case .appRestarted: "应用重新打开"
        }
    }
}

struct ArticleRecordingSession: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let profileID: UUID
    let article: ArticleContent
    let paragraphID: String?
    let previousRecordingID: UUID?
    let startedAt: Date
    var interruption: ArticleRecordingInterruption?
    var recordingLimit: TimeInterval { paragraphID == nil ? 360 : 120 }
    var stagingFileName: String { "\(profileID.uuidString.lowercased())-\(id.uuidString.lowercased()).m4a" }
    var finalRelativePath: String { "Articles/\(id.uuidString.lowercased()).m4a" }
}

struct ArticleRecording: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let profileID: UUID
    let article: ArticleContent
    let paragraphID: String?
    let previousRecordingID: UUID?
    let date: Date
    let duration: TimeInterval
    let sha256: String
    let completion: ArticleRecordingCompletion
    let interruption: ArticleRecordingInterruption?

    var relativeAudioPath: String { "Articles/\(id.uuidString.lowercased()).m4a" }
    var recordingLimit: TimeInterval { paragraphID == nil ? 360 : 120 }
    var scopeTitle: String {
        guard let paragraphID, let index = article.paragraphs.firstIndex(where: { $0.id == paragraphID }) else { return "全文" }
        return "第 \(index + 1) 段"
    }
    var isWholeArticleCompleted: Bool { paragraphID == nil && completion == .completed }
    var hasValidRecordingMetadata: Bool {
        duration.isFinite && (0.2...recordingLimit + 1).contains(duration)
            && sha256.count == 64 && sha256.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }
}

struct ArticleSelfReview: Codable, Equatable, Sendable {
    let note: String
    let changedAt: Date
}

struct ArticleState: Codable, Sendable {
    var progress: [ArticleProgress] = []
    var rereads: [ArticleProgress] = []
    var recordings: [ArticleRecording] = []
    var pendingRecording: ArticleRecordingSession?
    var omittedRecordingIDs: Set<UUID> = []
    var selfReviews: [UUID: ArticleSelfReview] = [:]

    init() {}
    private enum CodingKeys: String, CodingKey { case progress, rereads, recordings, pendingRecording, omittedRecordingIDs, selfReviews }
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        progress = try values.decodeIfPresent([ArticleProgress].self, forKey: .progress) ?? []
        rereads = try values.decodeIfPresent([ArticleProgress].self, forKey: .rereads) ?? []
        recordings = try values.decodeIfPresent([ArticleRecording].self, forKey: .recordings) ?? []
        pendingRecording = try values.decodeIfPresent(ArticleRecordingSession.self, forKey: .pendingRecording)
        omittedRecordingIDs = try values.decodeIfPresent(Set<UUID>.self, forKey: .omittedRecordingIDs) ?? []
        selfReviews = try values.decodeIfPresent([UUID: ArticleSelfReview].self, forKey: .selfReviews) ?? [:]
    }

    var requiredMediaPaths: [String] {
        recordings.filter { !omittedRecordingIDs.contains($0.id) }.map(\.relativeAudioPath)
    }

    mutating func prepareBackup(includeAudio: Bool) {
        pendingRecording = nil
        if !includeAudio { omittedRecordingIDs.formUnion(recordings.map(\.id)) }
    }

    func progress(for article: ArticleContent, rereadID: UUID? = nil) -> ArticleProgress? {
        if let rereadID { return rereads.first { $0.id == rereadID && $0.article.key == article.key } }
        return progress.first { $0.article.key == article.key }
    }

    func hasCompletedAloud(_ article: ArticleContent) -> Bool {
        let completed = recordings.filter { $0.article.key == article.key && $0.completion == .completed }
        return completed.contains(where: \.isWholeArticleCompleted)
            || Set(completed.compactMap(\.paragraphID)).isSuperset(of: article.paragraphs.map(\.id))
    }

    func validateForRestore(profileID: UUID) throws {
        var ids = Set<UUID>()
        var articleVersions: [String: ArticleContent] = [:]
        var progressKeys = Set<String>()
        func checkArticle(_ article: ArticleContent) throws {
            try article.validateForRestore()
            if let previous = articleVersions[article.key], previous != article { throw ArticleError.invalidRecord }
            articleVersions[article.key] = article
        }
        guard progress.allSatisfy({ progressKeys.insert($0.article.key).inserted }) else { throw ArticleError.invalidRecord }
        for item in progress + rereads {
            try checkArticle(item.article)
            guard ids.insert(item.id).inserted, item.profileID == profileID,
                  item.article.paragraphs.indices.contains(item.paragraphIndex),
                  item.startedAt.timeIntervalSinceReferenceDate.isFinite,
                  item.updatedAt.timeIntervalSinceReferenceDate.isFinite, item.updatedAt >= item.startedAt,
                  item.completedAt.map({ $0.timeIntervalSinceReferenceDate.isFinite && $0 >= item.startedAt && $0 <= item.updatedAt }) ?? true,
                  item.answers.allSatisfy({ key, value in item.article.questions.first { $0.id == key }?.options.indices.contains(value) == true }),
                  item.revealedQuestionIDs.isSubset(of: Set(item.article.questions.map(\.id)))
            else { throw ArticleError.invalidRecord }
        }
        guard Set(recordings.map(\.id)).count == recordings.count else { throw ArticleError.invalidRecord }
        let recorded = Dictionary(uniqueKeysWithValues: recordings.map { ($0.id, $0) })
        func checkPrevious(_ previousID: UUID?, article: ArticleContent, paragraphID: String?) throws {
            // An earlier recording may have been deleted independently of its later versions.
            guard let previousID, let previous = recorded[previousID] else { return }
            guard previous.article.key == article.key,
                  previous.paragraphID == paragraphID else { throw ArticleError.invalidRecord }
        }
        for recording in recordings {
            try checkArticle(recording.article)
            try checkPrevious(recording.previousRecordingID, article: recording.article, paragraphID: recording.paragraphID)
            guard ids.insert(recording.id).inserted, recording.profileID == profileID,
                  recording.hasValidRecordingMetadata, recording.date.timeIntervalSinceReferenceDate.isFinite,
                  recording.paragraphID.map({ id in recording.article.paragraphs.contains { $0.id == id } }) ?? true,
                  (recording.completion == .interrupted) == (recording.interruption != nil) else { throw ArticleError.invalidRecord }
            var visited: Set<UUID> = [recording.id]
            var predecessor = recording.previousRecordingID
            while let id = predecessor {
                guard visited.insert(id).inserted else { throw ArticleError.invalidRecord }
                guard let previous = recorded[id] else { break }
                predecessor = previous.previousRecordingID
            }
        }
        guard omittedRecordingIDs.isSubset(of: Set(recordings.map(\.id))) else { throw ArticleError.invalidRecord }
        guard selfReviews.allSatisfy({ recorded[$0.key] != nil && $0.value.note.utf8.count <= 4_000
            && $0.value.changedAt.timeIntervalSinceReferenceDate.isFinite }) else {
            throw ArticleError.invalidRecord
        }
        if let session = pendingRecording {
            try checkArticle(session.article)
            try checkPrevious(session.previousRecordingID, article: session.article, paragraphID: session.paragraphID)
            guard ids.insert(session.id).inserted, session.profileID == profileID,
                  session.startedAt.timeIntervalSinceReferenceDate.isFinite,
                  session.paragraphID.map({ id in session.article.paragraphs.contains { $0.id == id } }) ?? true
            else { throw ArticleError.invalidRecord }
        }
    }
}

enum ArticleError: LocalizedError, Equatable {
    case invalidRecord, missingRecording, invalidSelection, reviewTooLong
    var errorDescription: String? {
        switch self {
        case .invalidRecord: "文章学习记录不完整，无法使用。"
        case .missingRecording: "这份记录没有本机录音。未包含录音的备份仍保留阅读与朗读记录。"
        case .invalidSelection: "请选择文章中的一段或全文。"
        case .reviewTooLong: "自评文字过长，请缩短后再保存。"
        }
    }
}
