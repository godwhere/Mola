import Foundation

struct LearningState: Codable, Sendable {
    var lessonRun: LessonRun?
    var additionalLessonRuns: [String: LessonRun]?
    var listeningRuns: [ListeningRun] = []
    var attempts: [LearningAttempt] = []
    var exposures: [ContentExposure] = []
    var completions: [LessonCompletion] = []
    var rewards: [LessonReward] = []
    var reviewCards: [LearningReviewCard] = []
    var reviewLog: [LearningReviewLog] = []
    var expressions: [StudyExpression] = []

    var experience: Int { rewards.reduce(0) { $0 + $1.experience } }
    var lessonRuns: [LessonRun] { [lessonRun].compactMap { $0 } + (additionalLessonRuns?.map(\.value) ?? []) }
    var latestUnfinishedLesson: LessonRun? {
        lessonRuns.filter { $0.completedAt == nil }.max {
            let lhs = lastPracticeDate(for: $0)
            let rhs = lastPracticeDate(for: $1)
            return lhs == rhs ? $0.catalogID < $1.catalogID : lhs < rhs
        }
    }
    var activeListeningTest: ListeningRun? {
        listeningRuns.last { $0.isTest && $0.submittedAt == nil }
    }

    func lessonRun(for catalogID: String) -> LessonRun? {
        catalogID == LessonRun.correctionID ? lessonRun : additionalLessonRuns?[catalogID]
    }

    func lessonRun(id: UUID) -> LessonRun? {
        lessonRuns.first { $0.id == id }
    }

    func lastPracticeDate(for run: LessonRun) -> Date {
        if let latest = run.lastPracticedAt { return latest }
        let answer = attempts.lazy.filter { $0.runID == run.id }.map(\.submittedAt).max()
        let playback = exposures.lazy.filter { $0.runID == run.id }.map(\.date).max()
        return max(run.startedAt, answer ?? run.startedAt, playback ?? run.startedAt)
    }

    mutating func saveLessonRun(_ run: LessonRun, practicedAt: Date? = nil) {
        var run = run
        if let practicedAt {
            run.lastPracticedAt = max(run.lastPracticedAt ?? run.startedAt, practicedAt)
        }
        if run.catalogID == LessonRun.correctionID {
            lessonRun = run
        } else {
            if additionalLessonRuns == nil { additionalLessonRuns = [:] }
            additionalLessonRuns?[run.catalogID] = run
        }
    }
}

enum LearningOrigin: String, Codable, Sendable {
    case microLesson, professional, review
}

enum ListeningMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case study, timed

    var id: String { rawValue }
    var title: String { self == .study ? "学习模式" : "限时模式" }
}

enum ListeningSkill: String, Codable, CaseIterable, Identifiable, Sendable {
    case correction, denial, time, paraphrase, plural, mixed

    var id: String { rawValue }
    var label: String {
        switch self {
        case .correction: "识别改口"
        case .denial: "排除否定"
        case .time: "听写时间"
        case .paraphrase: "匹配同义"
        case .plural: "辨复数词尾"
        case .mixed: "综合复测"
        }
    }
}

enum ListeningDifficulty: String, Codable, CaseIterable, Identifiable, Sendable {
    case foundation, standard

    var id: String { rawValue }
    var label: String { self == .foundation ? "基础" : "标准" }
}

struct ListeningTestRules: Codable, Equatable, Sendable {
    let version: Int
    let durationSeconds: Int
    let difficulty: ListeningDifficulty
    let skills: [ListeningSkill]
}

struct ListeningTest: Codable, Identifiable, Equatable, Sendable {
    let material: ListeningMaterial
    let rules: ListeningTestRules

    var id: String { material.id }
}

enum ListeningInterruption: String, Codable, Sendable {
    case audioSession, leftDuringPlayback, mediaFailure

    var detail: String {
        switch self {
        case .audioSession: "系统中断了音频播放。已保存当时的作答。"
        case .leftDuringPlayback: "播放时离开了作答页。已保存当时的作答。"
        case .mediaFailure: "音轨未能完整播放。已保存当时的作答。"
        }
    }
}

enum LearningEvidence: String, Codable, Sendable {
    case independent, assisted, previouslySeen, delayedReview

    var label: String {
        switch self {
        case .independent: "首次独立作答"
        case .assisted: "辅助后练习"
        case .previouslySeen: "已接触材料 · 复习"
        case .delayedReview: "间隔复习"
        }
    }
}

enum LearningAnswer: Codable, Equatable, Sendable {
    case choice(String)
    case multiple([String])
    case text(String)

    var hasContent: Bool {
        switch self {
        case let .choice(value): !value.isEmpty
        case let .multiple(values): !values.isEmpty
        case let .text(value): !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

enum LearningAnswerRule: Codable, Equatable, Sendable {
    case choice(correctID: String)
    case multiple(correctIDs: [String], orderMatters: Bool)
    case text(accepted: [String], caseSensitive: Bool, maximumWords: Int)

    func accepts(_ answer: LearningAnswer?) -> Bool {
        switch (self, answer) {
        case let (.choice(correctID), .choice(id)):
            id == correctID
        case let (.multiple(correctIDs, orderMatters), .multiple(ids)):
            ids.count == correctIDs.count && (orderMatters ? ids == correctIDs : Set(ids) == Set(correctIDs))
        case let (.text(accepted, caseSensitive, limit), .text(value)):
            Self.wordCount(value) <= limit &&
                accepted.contains { Self.normalize($0, caseSensitive: caseSensitive) == Self.normalize(value, caseSensitive: caseSensitive) }
        default:
            false
        }
    }

    static func wordCount(_ value: String) -> Int {
        value.split(whereSeparator: \.isWhitespace).count
    }

    private static func normalize(_ value: String, caseSensitive: Bool) -> String {
        let normalized = value.precomposedStringWithCanonicalMapping
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return caseSensitive ? normalized : normalized.lowercased(with: Locale(identifier: "en_US_POSIX"))
    }
}

struct LearningQuestion: Codable, Equatable, Identifiable, Sendable {
    struct Option: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let text: String
    }

    let id: String
    let version: Int
    let ruleVersion: Int
    let prompt: String
    let instruction: String?
    let options: [Option]
    let rule: LearningAnswerRule
    let explanation: String
    let segmentID: String?
    let misconception: String
    var context: LearningQuestionContext? = nil

    func displayAnswer(_ answer: LearningAnswer?) -> String {
        switch answer {
        case let .choice(id): options.first { $0.id == id }?.text ?? id
        case let .multiple(ids): ids.map { id in options.first { $0.id == id }?.text ?? id }.joined(separator: "、")
        case let .text(value): value
        case nil: "未作答"
        }
    }

    var correctAnswerLabel: String {
        switch rule {
        case let .choice(id): displayAnswer(.choice(id))
        case let .multiple(ids, _): displayAnswer(.multiple(ids))
        case let .text(accepted, _, _): accepted.joined(separator: " / ")
        }
    }
}

struct ListeningSegment: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let start: TimeInterval
    let end: TimeInterval
    let text: String

    func isValid(for duration: TimeInterval) -> Bool {
        start.isFinite && end.isFinite && start >= 0 && start < end && end <= duration
    }
}

struct ListeningMaterial: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let version: Int
    let title: String
    let subtitle: String
    let audioName: String
    let duration: TimeInterval
    let segments: [ListeningSegment]
    let questions: [LearningQuestion]

    var transcript: String { segments.map(\.text).joined(separator: " ") }
    var sourceName: String { ImportedLearningCatalog.source(for: id) ?? LearningCatalog.sourceName }
}

struct StudyAssistance: Codable, Equatable, Sendable {
    var playCount = 0
    var openedTranscript = false
    var usedHint = false
    var adjustedPlayback = false

    var receivedHelp: Bool { playCount > 1 || openedTranscript || usedHint || adjustedPlayback }
}

struct LessonRun: Codable, Equatable, Identifiable, Sendable {
    static let correctionID = "academic.listening.correction"

    let id: UUID
    let version: Int
    let startedAt: Date
    let primary: ListeningMaterial
    var transfer: ListeningMaterial
    var step = 0
    var transferPreviouslySeen: Bool
    var draftAnswers: [String: LearningAnswer] = [:]
    var attemptIDs: [String: UUID] = [:]
    var assistance: [Int: StudyAssistance] = [:]
    var completedAt: Date?
    var lessonID: String?
    var cursor: Int?
    var lastPracticedAt: Date?

    var catalogID: String { lessonID ?? Self.correctionID }
}

struct ListeningRun: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let material: ListeningMaterial
    let mode: ListeningMode
    let startedAt: Date
    let deadline: Date?
    var lastInteractionAt: Date
    var materialPreviouslySeen: Bool
    var questionIndex = 0
    var draftAnswers: [String: LearningAnswer] = [:]
    var assistance = StudyAssistance()
    var attemptIDs: [UUID] = []
    var submittedAt: Date?
    var timeExpired = false
    var clockMovedBackward = false
    var testRules: ListeningTestRules?
    var playbackFinished: Bool?
    var interruption: ListeningInterruption?

    var isTest: Bool { testRules != nil }

    func remaining(at date: Date) -> TimeInterval? {
        guard let deadline else { return nil }
        return date < lastInteractionAt ? 0 : max(0, deadline.timeIntervalSince(date))
    }
}

struct LearningAttempt: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let runID: UUID
    let profileID: UUID
    let origin: LearningOrigin
    let mode: ListeningMode
    let material: ListeningMaterial
    let question: LearningQuestion
    let answer: LearningAnswer?
    let correct: Bool
    let evidence: LearningEvidence
    let assistance: StudyAssistance
    let startedAt: Date
    let submittedAt: Date
}

struct ContentExposure: Codable, Equatable, Sendable {
    let materialID: String
    let contentVersion: Int
    let runID: UUID
    let origin: LearningOrigin
    let date: Date
}

struct LessonCompletion: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let profileID: UUID
    let lessonID: String
    let lessonVersion: Int
    let date: Date
    let timeZoneID: String
    let dayKey: String
}

struct LessonReward: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let profileID: UUID
    let completionID: UUID
    let lessonID: String
    let ruleVersion: Int
    let experience: Int
}

struct LearningReviewCard: Codable, Equatable, Identifiable, Sendable {
    enum Prompt: Codable, Equatable, Sendable {
        case listening(material: ListeningMaterial, question: LearningQuestion)
        case reading(set: ReadingTestSet, questionID: String)
        case expression(StudyExpression)
    }

    let id: UUID
    let prompt: Prompt
    let originalAttemptID: UUID?
    var dueAt: Date
    var repetitions = 0
}

struct StudyExpression: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let text: String
    let note: String
    let sourceTitle: String
    let sourceActivityID: UUID?
    let createdAt: Date
    var target: FavoriteTarget? = nil
}

enum ReviewQuality: String, Codable, CaseIterable, Identifiable, Sendable {
    case forgot, hard, remembered, easy

    var id: String { rawValue }
    var label: String {
        switch self {
        case .forgot: "忘记"
        case .hard: "困难"
        case .remembered: "记得"
        case .easy: "轻松"
        }
    }

    func interval(repetitions: Int) -> TimeInterval {
        switch self {
        case .forgot: 10 * 60
        case .hard: 24 * 60 * 60
        case .remembered: Double(min(14, max(2, repetitions * 2))) * 24 * 60 * 60
        case .easy: Double(min(30, max(4, repetitions * 4))) * 24 * 60 * 60
        }
    }
}

struct LearningReviewLog: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let card: LearningReviewCard
    let recalledAnswer: LearningAnswer?
    let quality: ReviewQuality
    let reviewedAt: Date
    let nextReviewAt: Date
    let schedulerVersion: Int
}
