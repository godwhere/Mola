import Foundation

enum SpeakingMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case study, timed

    var id: Self { self }
    var title: String { self == .study ? "学习模式" : "限时模式" }
    var canPause: Bool { self == .study }
}

enum SpeakingTaskKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case short, part1, part2, part3

    var id: Self { self }
    var title: String {
        switch self {
        case .short: "短口语"
        case .part1: "Part 1"
        case .part2: "Part 2"
        case .part3: "Part 3"
        }
    }

    var recordingLimit: TimeInterval {
        switch self {
        case .short: 40
        case .part3: 300
        default: SpeakingRecordingSession.maximumDuration
        }
    }

    var isQuestionSet: Bool { self == .part1 || self == .part3 }
    var maximumQuestions: Int { self == .part3 ? 9 : 8 }
}

enum SpeakingEntry: String, Codable, Sendable {
    case learning, test, practice

    var title: String {
        switch self {
        case .learning: "日常短练"
        case .test: "正式测试"
        case .practice: "辅助练习"
        }
    }
}

struct SpeakingTaskContext: Codable, Equatable, Sendable {
    let kind: SpeakingTaskKind
    let entry: SpeakingEntry

    var mode: SpeakingMode { entry == .test ? .timed : .study }

    func draftKey(for cue: SpeakingCue) -> String {
        "\(entry.rawValue)|\(cue.id)|\(cue.version)"
    }
}

struct SpeakingQuestionMarker: Codable, Equatable, Identifiable, Sendable {
    let index: Int
    let offset: TimeInterval

    var id: Int { index }
}

struct SpeakingExposure: Codable, Sendable {
    let cueID: String
    let cueVersion: Int
    let entry: SpeakingEntry
    let firstSeenAt: Date
}

struct SpeakingFollowUpQuestion: Codable, Hashable, Sendable {
    /// Zero-based indices into the cue's formal questions; this prompt is not timed or counted.
    let questionIndices: [Int]
    let themeTitle: String
    let prompt: String

    func isValid(questionCount: Int) -> Bool {
        !questionIndices.isEmpty && Set(questionIndices).count == questionIndices.count
            && questionIndices.allSatisfy { (0..<questionCount).contains($0) }
            && !themeTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && themeTitle.utf8.count <= 1_000 && prompt.utf8.count <= 4_000
    }
}

struct SpeakingCue: Codable, Hashable, Sendable {
    let id: String
    let version: Int
    let title: String
    let prompt: String
    let points: [String]
    var followUpQuestions: [SpeakingFollowUpQuestion]? = nil

    var hasValidFollowUpQuestions: Bool {
        (followUpQuestions?.count ?? 0) <= 20
            && (followUpQuestions?.allSatisfy { $0.isValid(questionCount: points.count) } ?? true)
    }

    static let learningASkill = SpeakingCue(
        id: "speaking-skill-part-2", version: 1, title: "学会一项技能",
        prompt: "Describe a skill you learned.",
        points: [
            "what the skill was",
            "how you learned it",
            "why you wanted to learn it",
            "how you felt afterwards"
        ]
    )

    var assessmentPrompt: String { ([prompt] + points).joined(separator: "\n") }
}

struct SpeakingPreparation: Codable, Sendable {
    static let duration: TimeInterval = 60
    let startedAt: Date

    func secondsRemaining(at date: Date) -> Int {
        let elapsed = max(0, date.timeIntervalSince(startedAt))
        return Int(ceil(max(0, Self.duration - elapsed)))
    }
}

struct SpeakingDraft: Codable, Sendable {
    var mode: SpeakingMode = .study
    var notes = ""
    var preparation: SpeakingPreparation?

    var isUnfinished: Bool {
        preparation != nil || !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

enum RecordingInterruption: String, Codable, Sendable {
    case system, routeChanged, background, leftPractice, recordingError, appRestarted

    var description: String {
        switch self {
        case .system: "系统中断了录音。"
        case .routeChanged: "音频设备发生变化，录音已停止。"
        case .background: "应用进入后台，录音已停止。"
        case .leftPractice: "离开练习后，已停止录音。"
        case .recordingError: "录音写入中断。"
        case .appRestarted: "上次录音在退出时中断。"
        }
    }
}

struct SpeakingRecordingSession: Codable, Sendable {
    static let maximumDuration: TimeInterval = 120
    let id: UUID
    let profileID: UUID
    let cue: SpeakingCue
    let mode: SpeakingMode
    let previousAttemptID: UUID?
    let startedAt: Date
    var interruption: RecordingInterruption?
    var context: SpeakingTaskContext?
    var questionMarkers: [SpeakingQuestionMarker]?
    var preparationNotes: String?

    var recordingLimit: TimeInterval { context?.kind.recordingLimit ?? Self.maximumDuration }
    var activeQuestionIndex: Int { questionMarkers?.last?.index ?? 0 }
    var stagingFileName: String { "\(id.uuidString).m4a" }
    var finalRelativePath: String { "Recordings/\(stagingFileName)" }
}

struct SpeakingAttempt: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let profileID: UUID
    let cue: SpeakingCue
    let mode: SpeakingMode
    let previousAttemptID: UUID?
    let date: Date
    let duration: TimeInterval
    let sha256: String
    let interruption: RecordingInterruption?
    var context: SpeakingTaskContext?
    var questionMarkers: [SpeakingQuestionMarker]?
    var preparationNotes: String?

    var relativeAudioPath: String { "Recordings/\(id.uuidString).m4a" }
    var taskKind: SpeakingTaskKind { context?.kind ?? .part2 }
    var entry: SpeakingEntry { context?.entry ?? .practice }
    var recordingLimit: TimeInterval { taskKind.recordingLimit }

    var isCompletedTest: Bool { entry == .test && interruption == nil && !isPartialQuestionSet }
    var isPartialQuestionSet: Bool {
        guard taskKind.isQuestionSet else { return false }
        guard let last = questionMarkers?.last else { return true }
        return last.index + 1 < cue.points.count || duration - last.offset < 1
    }

    var summaryLabel: String {
        if interruption != nil { return "中断片段" }
        if entry == .test { return isCompletedTest ? "测试已提交" : "测试未完成" }
        return entry == .learning ? "短口语已保存" : "练习已保存"
    }

    var hasValidRecordingMetadata: Bool {
        guard (0.2 ... recordingLimit + 1).contains(duration),
              cue.hasValidFollowUpQuestions,
              (preparationNotes?.utf8.count ?? 0) <= 2_000,
              (taskKind == .short) == (entry == .learning),
              context.map({ $0.mode == mode }) ?? true else { return false }
        guard taskKind.isQuestionSet else { return questionMarkers?.isEmpty != false }
        guard (2...taskKind.maximumQuestions).contains(cue.points.count), let questionMarkers,
              !questionMarkers.isEmpty, questionMarkers.count <= cue.points.count,
              questionMarkers.first?.offset == 0 else { return false }
        for (index, mark) in questionMarkers.enumerated() {
            guard mark.index == index, (0...duration).contains(mark.offset) else { return false }
            if index > 0, mark.offset < questionMarkers[index - 1].offset { return false }
        }
        return true
    }
}

struct TranscriptRevision: Codable, Identifiable, Sendable {
    enum Origin: String, Codable, Sendable {
        case manual, localRecognition, edited

        var title: String {
            switch self {
            case .manual: "手动整理文本"
            case .localRecognition: "原始转写"
            case .edited: "编辑后文本"
            }
        }
    }

    let id: UUID
    let attemptID: UUID
    let parentRevisionID: UUID?
    let origin: Origin
    let text: String
    let createdAt: Date
}

struct SpeakingSelfReview: Codable, Sendable {
    let note: String
    let savedAt: Date
}

enum SpeakingFeedbackDimension: String, Codable, CaseIterable, Sendable {
    case organization, vocabulary, grammar

    var title: String {
        switch self {
        case .organization: "表达组织"
        case .vocabulary: "词汇"
        case .grammar: "语法"
        }
    }
}

struct SpeakingFeedbackNote: Codable, Equatable, Sendable {
    let dimension: SpeakingFeedbackDimension
    let evidence: String
    let observation: String
    let nextAction: String
}

struct SpeakingProviderUsage: Codable, Equatable, Sendable {
    let inputTokens: Int?
    let outputTokens: Int?
}

struct SpeakingAssessmentReport: Codable, Equatable, Sendable {
    let notes: [SpeakingFeedbackNote]
    let usage: SpeakingProviderUsage?
}

struct SpeakingAssessmentInput: Sendable {
    static let rubricVersion = 1
    static let promptVersion = 1
    static let maximumTranscriptBytes = 8_000

    let jobID: UUID
    let attemptID: UUID
    let cue: SpeakingCue
    let transcriptRevisionID: UUID
    let transcript: String
}

enum SpeakingAssessmentFailure: String, Codable, Sendable {
    case authentication, invalidResponse, rateLimited, requestRejected, unavailable, credentialChanged

    var message: String {
        switch self {
        case .authentication: "服务拒绝了凭证。请检查密钥与接收服务。"
        case .invalidResponse: "服务未返回可核对的建议。可以稍后重新提交。"
        case .rateLimited: "服务用量受限。请检查服务额度后再提交。"
        case .requestRejected: "服务拒绝了这次请求。请确认模型支持 JSON 反馈。"
        case .unavailable: "无法连接到服务。请检查网络与接收地址。"
        case .credentialChanged: "接入配置已变更。请重新确认发送内容。"
        }
    }
}

enum SpeakingAssessmentStatus: Codable, Equatable, Sendable {
    case running
    case succeeded(SpeakingAssessmentReport)
    case failed(SpeakingAssessmentFailure)
    case outcomeUnknown
    case cancelled

    var needsResubmissionNotice: Bool {
        switch self {
        case .outcomeUnknown, .cancelled: true
        default: false
        }
    }
}

struct SpeakingAssessmentJob: Codable, Identifiable, Sendable {
    let id: UUID
    let profileID: UUID
    let attemptID: UUID
    let transcriptRevisionID: UUID
    let providerName: String
    let providerModel: String
    let recipient: String
    let inputHash: String
    let rubricVersion: Int
    let promptVersion: Int
    let createdAt: Date
    var status: SpeakingAssessmentStatus
}

struct SpeakingState: Codable, Sendable {
    var draft = SpeakingDraft()
    var taskDrafts: [String: SpeakingDraft]?
    var exposures: [SpeakingExposure]?
    var pendingRecording: SpeakingRecordingSession?
    var attempts: [SpeakingAttempt] = []
    var transcriptRevisions: [TranscriptRevision] = []
    var selfReviews: [UUID: SpeakingSelfReview] = [:]
    var assessments: [SpeakingAssessmentJob] = []
    var recordingOmittedFromBackup: Set<UUID> = []

    var hasUnfinishedShortTask: Bool { hasUnfinishedTask(in: .learning) }
    var hasUnfinishedTest: Bool { hasUnfinishedTask(in: .test) }

    func hasSeen(_ cue: SpeakingCue) -> Bool {
        if exposures?.contains(where: { $0.cueID == cue.id }) == true { return true }
        if attempts.contains(where: { $0.cue.id == cue.id }) { return true }
        return cue.id == SpeakingCue.learningASkill.id && draft.isUnfinished
    }

    func hasExposure(for cue: SpeakingCue, entry: SpeakingEntry) -> Bool {
        exposures?.contains { $0.cueID == cue.id && $0.cueVersion == cue.version && $0.entry == entry } ?? false
    }

    mutating func recordExposure(for cue: SpeakingCue, entry: SpeakingEntry, date: Date) {
        guard !hasExposure(for: cue, entry: entry) else { return }
        var results = exposures ?? []
        results.append(SpeakingExposure(cueID: cue.id, cueVersion: cue.version, entry: entry, firstSeenAt: date))
        exposures = results
    }

    func draft(for cue: SpeakingCue, context: SpeakingTaskContext?) -> SpeakingDraft {
        guard let context else { return draft }
        return taskDrafts?[context.draftKey(for: cue)] ?? SpeakingDraft(mode: context.mode)
    }

    func hasUnfinishedAnswer(for cue: SpeakingCue, context: SpeakingTaskContext) -> Bool {
        (pendingRecording?.context == context && pendingRecording?.cue == cue)
            || draft(for: cue, context: context).isUnfinished
    }

    mutating func setDraft(_ value: SpeakingDraft, for cue: SpeakingCue, context: SpeakingTaskContext?) {
        guard let context else {
            draft = value
            return
        }
        let key = context.draftKey(for: cue)
        if value.isUnfinished {
            var drafts = taskDrafts ?? [:]
            drafts[key] = value
            taskDrafts = drafts
        } else {
            taskDrafts?.removeValue(forKey: key)
        }
    }

    private func hasUnfinishedTask(in entry: SpeakingEntry) -> Bool {
        if pendingRecording?.context?.entry == entry { return true }
        return taskDrafts?.contains { key, draft in
            key.hasPrefix(entry.rawValue + "|") && draft.isUnfinished
        } ?? false
    }

    var requiredMediaPaths: Set<String> {
        Set(attempts.compactMap { attempt in
            recordingOmittedFromBackup.contains(attempt.id) ? nil : attempt.relativeAudioPath
        })
    }

    mutating func prepareBackup(includeAudio: Bool) {
        if !includeAudio {
            recordingOmittedFromBackup.formUnion(attempts.map(\.id))
        }
        pendingRecording = nil
        recoverInterruptedAssessments(activeIDs: [])
    }

    mutating func recoverInterruptedAssessments(activeIDs: Set<UUID>) {
        for index in assessments.indices where assessments[index].status == .running &&
            !activeIDs.contains(assessments[index].id) {
            assessments[index].status = .outcomeUnknown
        }
    }
}
