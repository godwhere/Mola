import Foundation

struct ReadingState: Codable, Sendable {
    var activeRun: ReadingRun?
    var attempts: [ReadingAttempt] = []
    var exposures: [ReadingExposure] = []

    func validateForRestore(profileID: UUID) throws {
        var runIDs = Set<UUID>()
        var previouslySeen = Set<String>()
        var expectedExposures: [ReadingExposure] = []
        for attempt in attempts {
            try attempt.run.validateForRestore(profileID: profileID)
            guard runIDs.insert(attempt.id).inserted,
                  attempt.submittedAt.timeIntervalSinceReferenceDate.isFinite,
                  attempt.run.previouslySeen == previouslySeen.contains(attempt.run.set.id),
                  (0 ... attempt.run.set.limitSeconds).contains(attempt.elapsedSeconds),
                  attempt.completion != .timedOut || attempt.elapsedSeconds == attempt.run.set.limitSeconds
            else { throw ReadingTestError.invalidRecord }
            previouslySeen.insert(attempt.run.set.id)
            expectedExposures.append(attempt.run.exposure)
        }
        if let activeRun {
            try activeRun.validateForRestore(profileID: profileID)
            guard runIDs.insert(activeRun.id).inserted,
                  activeRun.previouslySeen == previouslySeen.contains(activeRun.set.id)
            else { throw ReadingTestError.invalidRecord }
            expectedExposures.append(activeRun.exposure)
        }
        guard exposures == expectedExposures else { throw ReadingTestError.invalidRecord }
    }
}

enum ReadingQuestionKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case singleChoice, shortAnswer, trueFalseNotGiven
    case yesNoNotGiven, matchingHeadings, matchingInformation, matchingFeatures, matchingSentenceEndings
    case sentenceCompletion, summaryCompletion, summaryCompletionBank
    case tableCompletion, noteCompletion, flowChartCompletion, diagramLabelling

    var id: Self { self }

    var title: String {
        switch self {
        case .singleChoice: "单选"
        case .shortAnswer: "短填空"
        case .trueFalseNotGiven: "事实判断"
        case .yesNoNotGiven: "观点判断"
        case .matchingHeadings: "标题匹配"
        case .matchingInformation: "信息匹配"
        case .matchingFeatures: "特征匹配"
        case .matchingSentenceEndings: "句尾匹配"
        case .sentenceCompletion: "句子填空"
        case .summaryCompletion: "摘要填空"
        case .summaryCompletionBank: "选词摘要"
        case .tableCompletion: "表格填空"
        case .noteCompletion: "笔记填空"
        case .flowChartCompletion: "流程填空"
        case .diagramLabelling: "图示标注"
        }
    }

    var usesTextAnswer: Bool {
        switch self {
        case .shortAnswer, .sentenceCompletion, .summaryCompletion,
             .tableCompletion, .noteCompletion, .flowChartCompletion, .diagramLabelling: true
        default: false
        }
    }
}

enum ReadingDifficulty: String, Codable, CaseIterable, Identifiable, Sendable {
    case foundation, intermediate, advanced

    var id: Self { self }

    var title: String {
        switch self {
        case .foundation: "基础"
        case .intermediate: "进阶"
        case .advanced: "挑战"
        }
    }
}

enum ReadingJudgment: String, CaseIterable, Sendable {
    case trueFact = "true"
    case falseFact = "false"
    case notGiven = "not-given"

    var title: String {
        switch self {
        case .trueFact: "True"
        case .falseFact: "False"
        case .notGiven: "Not Given"
        }
    }

    static var options: [LearningQuestion.Option] {
        allCases.map { LearningQuestion.Option(id: $0.rawValue, text: $0.title) }
    }
}

enum ReadingOpinionJudgment: String, CaseIterable, Sendable {
    case yes, no
    case notGiven = "not-given"

    var title: String {
        switch self {
        case .yes: "Yes"
        case .no: "No"
        case .notGiven: "Not Given"
        }
    }

    static var options: [LearningQuestion.Option] {
        allCases.map { LearningQuestion.Option(id: $0.rawValue, text: $0.title) }
    }
}

struct ReadingParagraph: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let text: String
}

struct ReadingTextSpan: Codable, Equatable, Hashable, Identifiable, Sendable {
    let paragraphID: String
    let startUTF16: Int
    let endUTF16: Int
    let excerpt: String

    var id: Self { self }

    static func locate(_ query: String, in paragraph: ReadingParagraph) -> [Self] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty, needle.utf8.count <= 1_000 else { return [] }
        let text = paragraph.text
        var occurrences: [Self] = []
        var cursor = text.startIndex
        while cursor < text.endIndex, occurrences.count < 30,
              let range = text.range(of: needle, options: [.caseInsensitive], range: cursor ..< text.endIndex) {
            let utf16 = NSRange(range, in: text)
            let span = Self(paragraphID: paragraph.id, startUTF16: utf16.location,
                            endUTF16: utf16.location + utf16.length, excerpt: String(text[range]))
            if span.range(in: paragraph) != nil { occurrences.append(span) }
            cursor = range.upperBound
        }
        return occurrences
    }

    func range(in paragraph: ReadingParagraph) -> Range<String.Index>? {
        let text = paragraph.text
        guard paragraph.id == paragraphID, startUTF16 >= 0, endUTF16 > startUTF16, endUTF16 <= text.utf16.count,
              let range = Range(NSRange(location: startUTF16, length: endUTF16 - startUTF16), in: text),
              text.indices.contains(range.lowerBound),
              range.upperBound == text.endIndex || text.indices.contains(range.upperBound),
              String(text[range]) == excerpt else {
            return nil
        }
        return range
    }
}

struct ReadingQuestion: Codable, Equatable, Identifiable, Sendable {
    let kind: ReadingQuestionKind
    let item: LearningQuestion
    let evidence: ReadingTextSpan
    let paraphrase: String
    let context: LearningQuestionContext?

    init(kind: ReadingQuestionKind, item: LearningQuestion, evidence: ReadingTextSpan,
         paraphrase: String, context: LearningQuestionContext? = nil) {
        self.kind = kind
        self.item = item
        self.evidence = evidence
        self.paraphrase = paraphrase
        self.context = context
    }

    var id: String { item.id }

    func supports(_ answer: LearningAnswer) -> Bool {
        if kind.usesTextAnswer {
            if case let .text(text) = answer { return text.utf8.count <= 1_000 }
        } else if case let .choice(id) = answer {
            return item.options.contains { $0.id == id }
        }
        return false
    }
}

struct ReadingTestSet: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let version: Int
    let title: String
    let summary: String
    let difficulty: ReadingDifficulty
    let limitSeconds: Int
    let paragraphs: [ReadingParagraph]
    let questions: [ReadingQuestion]

    var questionKinds: [ReadingQuestionKind] {
        ReadingQuestionKind.allCases.filter { kind in questions.contains { $0.kind == kind } }
    }

    var limitLabel: String { "\(limitSeconds / 60) 分钟" }
    var sourceName: String { ImportedLearningCatalog.source(for: id) ?? "雅思魔啦 · 自编教学材料" }

    // Only show letters that are part of the task, never generated paragraph numbers.
    var referencedParagraphs: Set<String> {
        let letters = Set(paragraphs.map(\.id).filter { $0.wholeMatch(of: #/[A-Z]/#) != nil })
        guard !letters.isEmpty else { return [] }
        if questions.contains(where: { $0.kind == .matchingInformation || $0.kind == .matchingHeadings }) {
            return letters
        }
        let references = questions.flatMap { question in
            question.item.prompt.matches(of: #/[Pp]aragraph ([A-Z])\b/#).map { String($0.1) }
        }
        return letters.intersection(references)
    }

    func contains(_ span: ReadingTextSpan) -> Bool {
        guard let paragraph = paragraphs.first(where: { $0.id == span.paragraphID }) else { return false }
        return span.range(in: paragraph) != nil
    }

    func validateForRestore() throws {
        guard !id.isEmpty, version > 0, !title.isEmpty, (1 ... 40).contains(paragraphs.count),
              (1 ... 40).contains(questions.count), (60 ... 3_600).contains(limitSeconds),
              Set(paragraphs.map(\.id)).count == paragraphs.count,
              Set(questions.map(\.id)).count == questions.count,
              paragraphs.allSatisfy({ !$0.id.isEmpty && (1 ... 24_000).contains($0.text.utf8.count) }) else {
            throw ReadingTestError.invalidTestSet
        }
        for question in questions {
            let item = question.item
            guard !item.id.isEmpty, item.version > 0, item.ruleVersion > 0, !item.prompt.isEmpty,
                  !item.explanation.isEmpty, !item.misconception.isEmpty, !question.paraphrase.isEmpty,
                  contains(question.evidence), Set(item.options.map(\.id)).count == item.options.count,
                  question.context?.isValid ?? true
            else { throw ReadingTestError.invalidTestSet }
            switch (question.kind, item.rule) {
            case let (.singleChoice, .choice(correct)):
                guard (2 ... 8).contains(item.options.count), question.supports(.choice(correct))
                else { throw ReadingTestError.invalidTestSet }
            case let (.trueFalseNotGiven, .choice(correct)):
                guard item.options == ReadingJudgment.options, question.supports(.choice(correct))
                else { throw ReadingTestError.invalidTestSet }
            case let (.yesNoNotGiven, .choice(correct)):
                guard item.options == ReadingOpinionJudgment.options, question.supports(.choice(correct))
                else { throw ReadingTestError.invalidTestSet }
            case let (kind, .choice(correct)) where !kind.usesTextAnswer:
                guard (2 ... 12).contains(item.options.count), question.supports(.choice(correct)),
                      item.options.allSatisfy({ !$0.id.isEmpty && !$0.text.isEmpty })
                else { throw ReadingTestError.invalidTestSet }
            case let (kind, .text(accepted, _, limit)) where kind.usesTextAnswer:
                guard item.options.isEmpty, item.instruction?.isEmpty == false,
                      (1 ... 9).contains(limit), (1 ... 15).contains(accepted.count),
                      accepted.allSatisfy({ LearningAnswerRule.wordCount($0) > 0 && item.rule.accepts(.text($0)) })
                else { throw ReadingTestError.invalidTestSet }
            default:
                throw ReadingTestError.invalidTestSet
            }
        }
    }
}

enum ReadingPanel: String, Codable, CaseIterable, Identifiable, Sendable {
    case passage, questions

    var id: Self { self }
    var title: String { self == .passage ? "阅读原文" : "作答题目" }
}

struct ReadingExposure: Codable, Equatable, Sendable {
    let runID: UUID
    let setID: String
    let setVersion: Int
    let openedAt: Date
}

struct ReadingRun: Codable, Identifiable, Sendable {
    let id: UUID
    let profileID: UUID
    let set: ReadingTestSet
    let startedAt: Date
    let deadline: Date
    let previouslySeen: Bool

    var lastObservedAt: Date
    var panel = ReadingPanel.passage
    var questionIndex = 0
    var passagePosition: String?
    var markers: [ReadingTextSpan] = []
    var draftAnswers: [String: LearningAnswer] = [:]
    var firstAnswers: [String: LearningAnswer] = [:]

    var exposure: ReadingExposure {
        ReadingExposure(runID: id, setID: set.id, setVersion: set.version, openedAt: startedAt)
    }

    var answeredCount: Int { draftAnswers.values.count(where: \.hasContent) }

    func remaining(at now: Date) -> TimeInterval {
        min(Double(set.limitSeconds), max(0, deadline.timeIntervalSince(now)))
    }

    func terminalReason(at now: Date) -> ReadingCompletion? {
        if now < lastObservedAt { return .interrupted }
        return now >= deadline ? .timedOut : nil
    }

    func validateForRestore(profileID expected: UUID) throws {
        try set.validateForRestore()
        let span = deadline.timeIntervalSince(startedAt)
        guard profileID == expected, abs(span - Double(set.limitSeconds)) < 0.1,
              startedAt <= lastObservedAt, lastObservedAt < deadline,
              set.questions.indices.contains(questionIndex),
              passagePosition == nil || set.paragraphs.contains(where: { $0.id == passagePosition }),
              markers.count <= 100, Set(markers).count == markers.count, markers.allSatisfy(set.contains),
              validAnswers(draftAnswers), validAnswers(firstAnswers), firstAnswers.values.allSatisfy(\.hasContent)
        else { throw ReadingTestError.invalidRecord }
    }

    private func validAnswers(_ answers: [String: LearningAnswer]) -> Bool {
        answers.allSatisfy { id, answer in set.questions.first { $0.id == id }?.supports(answer) == true }
    }
}

enum ReadingCompletion: String, Codable, Sendable {
    case submitted, timedOut, interrupted

    var title: String {
        switch self {
        case .submitted: "已提交"
        case .timedOut: "到时自动提交"
        case .interrupted: "系统时间变化 · 已保存"
        }
    }
}

struct ReadingAttempt: Codable, Identifiable, Sendable {
    let run: ReadingRun
    let completion: ReadingCompletion
    let submittedAt: Date
    let elapsedSeconds: Int

    var id: UUID { run.id }
    var score: Int { run.set.questions.count { $0.item.rule.accepts(run.draftAnswers[$0.id]) } }
}

enum ReadingTestError: LocalizedError, Equatable {
    case invalidTestSet, invalidRecord, activeTestExists, testUnavailable, invalidAnswer, markerLimit

    var errorDescription: String? {
        switch self {
        case .invalidTestSet: "题组内容不完整或版本不受支持。"
        case .invalidRecord: "阅读记录的题目、作答或原文标记无效。"
        case .activeTestExists: "已有进行中的阅读测试，请先完成该场。"
        case .testUnavailable: "这场阅读测试已提交或不可用。"
        case .invalidAnswer: "答案格式无效。请检查内容或缩短输入。"
        case .markerLimit: "一场测试最多保存 100 处标记。"
        }
    }
}
