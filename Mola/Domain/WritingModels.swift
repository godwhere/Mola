import Foundation

enum WritingQuestionType: String, Codable, CaseIterable, Identifiable, Sendable {
    case opinion, discussion, causes, advantages, twoQuestions
    case barChart, lineChart, pieChart, table, process, map, mixedChart

    var id: Self { self }

    var title: String {
        switch self {
        case .opinion: "观点题"
        case .discussion: "双边讨论"
        case .causes: "原因与措施"
        case .advantages: "利弊权衡"
        case .twoQuestions: "双问"
        case .barChart: "柱状图"
        case .lineChart: "折线图"
        case .pieChart: "饼图"
        case .table: "数据表格"
        case .process: "流程图"
        case .map: "地图与规划"
        case .mixedChart: "组合图表"
        }
    }

    var isTask1: Bool {
        switch self {
        case .barChart, .lineChart, .pieChart, .table, .process, .map, .mixedChart: true
        default: false
        }
    }
}

struct WritingTask: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let version: Int
    let title: String
    let type: WritingQuestionType
    let situation: String
    let instruction: String
    let checkpoints: [String]
    let exampleOutline: [String]
    let exampleParagraph: String
    var context: LearningQuestionContext? = nil

    static let seconds = 40 * 60
    static let wordTarget = 250
    static let source = "雅思魔啦 · 自编练习"
    var isTask1: Bool { type.isTask1 }
    var taskLabel: String { isTask1 ? "Academic Task 1" : "Academic Task 2" }
    var timeLimit: Int { isTask1 ? 20 * 60 : Self.seconds }
    var minimumWords: Int { isTask1 ? 150 : Self.wordTarget }
    var sourceName: String { ImportedLearningCatalog.source(for: id) ?? Self.source }
    var hasReferenceParagraph: Bool { !exampleParagraph.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var isValid: Bool {
        version > 0 && !id.isEmpty && !title.isEmpty && !situation.isEmpty && !instruction.isEmpty
            && !checkpoints.isEmpty && !exampleOutline.isEmpty
            && (context?.isValid ?? true) && (!isTask1 || context?.imageName != nil)
    }
}

struct WritingInput: Codable, Equatable, Sendable {
    var outline = ""
    var essay = ""

    var hasEssay: Bool { !essay.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var isValid: Bool { outline.utf8.count <= 12_000 && essay.utf8.count <= 80_000 }

    static func wordCount(_ text: String) -> Int {
        text.matches(of: /[A-Za-z0-9]+(?:[’'-][A-Za-z0-9]+)*/).count
    }

    var paragraphs: Int {
        essay.components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
    }
}

struct WritingDraft: Codable, Identifiable, Sendable {
    let id: UUID
    let ownerID: UUID
    let task: WritingTask
    let previousID: UUID?
    let startedAt: Date
    let deadline: Date?
    var changedAt: Date
    var input: WritingInput

    var isRevision: Bool { previousID != nil }

    func remaining(at now: Date) -> TimeInterval? {
        guard let deadline else { return nil }
        guard now >= changedAt else { return 0 }
        return max(0, deadline.timeIntervalSince(now))
    }
}

enum WritingFinish: String, Codable, Sendable {
    case submitted, expired, clockChanged

    var title: String {
        switch self {
        case .submitted: "已提交"
        case .expired: "到时提交"
        case .clockChanged: "时间变更中断"
        }
    }
}

struct WritingAttempt: Codable, Identifiable, Sendable {
    let id: UUID
    let ownerID: UUID
    let task: WritingTask
    let previousID: UUID?
    let startedAt: Date
    let submittedAt: Date
    let finish: WritingFinish
    let input: WritingInput

    var isRevision: Bool { previousID != nil }
    var wordCount: Int { WritingInput.wordCount(input.essay) }
    var elapsed: TimeInterval { max(0, submittedAt.timeIntervalSince(startedAt)) }
}

enum WritingCriterion: String, Codable, CaseIterable, Identifiable, Sendable {
    case response, cohesion, vocabulary, grammar

    var id: Self { self }

    var title: String {
        switch self {
        case .response: "任务回应"
        case .cohesion: "连贯与衔接"
        case .vocabulary: "词汇资源"
        case .grammar: "语法范围与准确性"
        }
    }

    var checklist: String {
        switch self {
        case .response: "逐项对照题目，圈出立场和每个理由的解释或例子。"
        case .cohesion: "每段围绕一个明确的观点，代词有指向，段落之间能读出关系。"
        case .vocabulary: "选一个表达不够准确的短语，试着用更贴合语境的词来改写。"
        case .grammar: "找一个复杂句，检查主谓一致、从句关系和断句。"
        }
    }

    func title(for task: WritingTask) -> String {
        self == .response && task.isTask1 ? "任务完成情况" : title
    }

    func checklist(for task: WritingTask) -> String {
        guard task.isTask1 else { return checklist }
        switch self {
        case .response: return "是否有清晰概述？关键特征、数据、单位、时间或流程关系是否与材料一致？避免添加材料没有说明的原因和个人观点。"
        case .cohesion: return "按主要趋势、对比或阶段组织段落，避免机械逐项罗列；指代与比较对象应清楚。"
        case .vocabulary: return "核对比较、比例、变化或位置的表达，选词是否准确，是否夸大图中差异。"
        case .grammar: return "检查时态、比较结构、主谓一致；流程描述中需要时使用被动语态。"
        }
    }
}

enum WritingReviewLevel: String, Codable, CaseIterable, Identifiable, Sendable {
    case checkAgain, met, priority

    var id: Self { self }

    var title: String {
        switch self {
        case .checkAgain: "待核对"
        case .met: "有证据"
        case .priority: "先修改"
        }
    }
}

struct WritingSelfReview: Codable, Equatable, Sendable {
    var ratings: [WritingCriterion: WritingReviewLevel] = [:]
    var nextChange = ""

    var isValid: Bool { nextChange.utf8.count <= 4_000 }
}

struct WritingState: Codable, Sendable {
    var drafts: [WritingDraft] = []
    var attempts: [WritingAttempt] = []
    var reviews: [UUID: WritingSelfReview] = [:]

    var activeTest: WritingDraft? {
        drafts.filter { !$0.isRevision }.max { $0.changedAt < $1.changedAt }
    }

    func validateForRestore(profileID: UUID) throws {
        var history: [UUID: WritingAttempt] = [:]
        for attempt in attempts {
            guard attempt.ownerID == profileID, attempt.task.isValid, attempt.input.isValid,
                  attempt.submittedAt >= attempt.startedAt,
                  attempt.isRevision || attempt.elapsed <= Double(attempt.task.timeLimit),
                  history.updateValue(attempt, forKey: attempt.id) == nil else {
                throw StudyStorageError.invalidSnapshot
            }
        }
        var ids = Set(history.keys)
        for draft in drafts {
            guard draft.ownerID == profileID, draft.task.isValid, draft.input.isValid,
                  draft.changedAt >= draft.startedAt, ids.insert(draft.id).inserted,
                  draft.deadline == (draft.isRevision ? nil : draft.startedAt.addingTimeInterval(Double(draft.task.timeLimit))),
                  matchesParent(draft.previousID, task: draft.task, startedAt: draft.startedAt, history: history),
                  draft.deadline.map({ draft.changedAt <= $0 }) ?? true else {
                throw StudyStorageError.invalidSnapshot
            }
        }
        guard attempts.allSatisfy({ matchesParent($0.previousID, task: $0.task, startedAt: $0.startedAt, history: history) }),
              reviews.allSatisfy({ history[$0.key] != nil && $0.value.isValid }) else {
            throw StudyStorageError.invalidSnapshot
        }
    }

    private func matchesParent(_ id: UUID?, task: WritingTask, startedAt: Date, history: [UUID: WritingAttempt]) -> Bool {
        guard let id else { return true }
        guard let parent = history[id] else { return false }
        return parent.task == task && parent.submittedAt <= startedAt && !parent.isRevision
    }
}

enum WritingIssue: LocalizedError {
    case missing, empty, tooLong, expired

    var errorDescription: String? {
        switch self {
        case .missing: "找不到这份写作记录。"
        case .empty: "请先在正文写下至少一句。"
        case .tooLong: "本地稿件超过保存上限，请缩短正文或提纲。"
        case .expired: "作答时间已经结束，已保存的内容会提交。"
        }
    }
}
