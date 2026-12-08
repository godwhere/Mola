import Foundation

enum GrammarCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case sentence, nouns, pronouns, tense, questions, modals, comparison, prepositions, verbPatterns, passive, clauses, application

    var id: String { rawValue }
    var title: String {
        switch self {
        case .sentence: "句子骨架"
        case .nouns: "名词与限定"
        case .pronouns: "代词与指代"
        case .tense: "动词与时间"
        case .questions: "提问与否定"
        case .modals: "情态与态度"
        case .comparison: "描述与比较"
        case .prepositions: "介词与搭配"
        case .verbPatterns: "动词结构"
        case .passive: "被动与转述"
        case .clauses: "连接与从句"
        case .application: "雅思句子运用"
        }
    }
}

enum GrammarDifficulty: String, Codable, CaseIterable, Identifiable, Sendable {
    case foundation, developing, extending
    var id: String { rawValue }
    var title: String {
        switch self {
        case .foundation: "基础 · A1–A2"
        case .developing: "进阶 · B1"
        case .extending: "拓展 · B2"
        }
    }
}

struct GrammarExampleFocus: Codable, Equatable, Sendable {
    let form: String
    let anchor: String?

    init(_ form: String, anchor: String? = nil) {
        self.form = form
        self.anchor = anchor
    }
}

struct GrammarExamplePair: Codable, Equatable, Sendable {
    let first: String
    let firstTranslation: String
    let second: String
    let secondTranslation: String
    let explanation: String
    var firstFocus: GrammarExampleFocus?
    var secondFocus: GrammarExampleFocus?
}

struct GrammarQuestion: Codable, Equatable, Identifiable, Sendable {
    struct Option: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let text: String
    }
    let id: String
    let prompt: String
    let options: [Option]
    let correctOptionID: String
    let explanation: String
    let hint: String

    var correctAnswer: String { options.first { $0.id == correctOptionID }?.text ?? "" }
    var isValid: Bool {
        !id.isEmpty && !prompt.isEmpty && !explanation.isEmpty && !hint.isEmpty &&
        (2...5).contains(options.count) && Set(options.map(\.id)).count == options.count &&
        Set(options.map(\.text)).count == options.count &&
        options.allSatisfy { !$0.id.isEmpty && !$0.text.isEmpty } &&
        options.contains { $0.id == correctOptionID }
    }
}

struct GrammarLesson: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let version: Int
    let category: GrammarCategory
    let title: String
    let summary: String
    let difficulty: GrammarDifficulty
    let useWhen: String
    let rule: String
    let examples: [GrammarExamplePair]
    let commonMistakes: [String]
    let questions: [GrammarQuestion]
    let transferPrompt: String
    let transferExample: String
    let transferTranslation: String

    var source: String { ImportedGrammarCatalog.source(for: id) ?? "雅思魔啦 · 原创语法练习" }
    var isValid: Bool {
        !id.isEmpty && version > 0 && !title.isEmpty && !summary.isEmpty && !useWhen.isEmpty && !rule.isEmpty &&
        (2...3).contains(examples.count) && examples.allSatisfy {
            !$0.first.isEmpty && !$0.second.isEmpty && !$0.firstTranslation.isEmpty &&
            !$0.secondTranslation.isEmpty && !$0.explanation.isEmpty
        } && !commonMistakes.isEmpty && commonMistakes.allSatisfy { !$0.isEmpty } &&
        (3...5).contains(questions.count) && Set(questions.map(\.id)).count == questions.count &&
        questions.allSatisfy(\.isValid) && !transferPrompt.isEmpty && !transferExample.isEmpty && !transferTranslation.isEmpty
    }
}

enum GrammarMode: String, Codable, Sendable {
    case short, full, review
    var title: String {
        switch self {
        case .short: "语法短练"
        case .full: "语法学习"
        case .review: "语法复习"
        }
    }
}

enum GrammarStage: String, Codable, Sendable { case lesson, questions, transfer, completed }

enum GrammarReviewScope: String, Codable, Sendable {
    case lessonMistakes
}

struct GrammarResponse: Codable, Equatable, Sendable {
    let questionID: String
    let optionID: String
    let assisted: Bool
    let answeredAt: Date
}

struct GrammarRun: Codable, Identifiable, Sendable {
    let id: UUID
    let profileID: UUID
    let lesson: GrammarLesson
    let mode: GrammarMode
    let questionIDs: [String]
    let startedAt: Date
    var stage = GrammarStage.lesson
    var questionIndex = 0
    var selections: [String: String] = [:]
    var responses: [GrammarResponse] = []
    var hintQuestionIDs: [String] = []
    var explanationQuestionIDs: [String] = []
    var transferText = ""
    var transferReferenceViewed = false
    var completedAt: Date?
    var reviewScope: GrammarReviewScope?

    var title: String { reviewScope == .lessonMistakes ? "本课错题重练" : mode.title }
    var questions: [GrammarQuestion] { questionIDs.compactMap { id in lesson.questions.first { $0.id == id } } }
    var currentQuestion: GrammarQuestion? { questions.indices.contains(questionIndex) ? questions[questionIndex] : nil }
    var correctCount: Int { responses.filter { response in questions.contains { $0.id == response.questionID && $0.correctOptionID == response.optionID } }.count }
    var independentCorrectCount: Int {
        responses.filter { response in !response.assisted && questions.contains { $0.id == response.questionID && $0.correctOptionID == response.optionID } }.count
    }
    var needsReviewQuestionIDs: [String] {
        questions.filter { question in
            guard let response = response(for: question.id) else { return false }
            return response.assisted || response.optionID != question.correctOptionID
        }.map(\.id)
    }

    func response(for questionID: String) -> GrammarResponse? { responses.first { $0.questionID == questionID } }
    func hasSupport(for questionID: String) -> Bool { hintQuestionIDs.contains(questionID) || explanationQuestionIDs.contains(questionID) }

    var isValid: Bool {
        let ids = Set(questionIDs)
        guard lesson.isValid, !ids.isEmpty, ids.count == questionIDs.count,
              ids.isSubset(of: Set(lesson.questions.map(\.id))),
              (0..<questionIDs.count).contains(questionIndex),
              Set(responses.map(\.questionID)).count == responses.count,
              Set(hintQuestionIDs).count == hintQuestionIDs.count,
              Set(explanationQuestionIDs).count == explanationQuestionIDs.count,
              Set(hintQuestionIDs).isSubset(of: ids), Set(explanationQuestionIDs).isSubset(of: ids),
              Set(selections.keys).isSubset(of: ids), transferText.utf8.count <= 8_000,
              startedAt.timeIntervalSince1970.isFinite else { return false }
        if reviewScope != nil && mode != .review { return false }
        if mode == .short && !(2...3).contains(questionIDs.count) { return false }
        if mode == .full && questionIDs != lesson.questions.map(\.id) { return false }
        for (id, choice) in selections {
            guard questions.first(where: { $0.id == id })?.options.contains(where: { $0.id == choice }) == true else { return false }
        }
        for response in responses {
            guard let question = questions.first(where: { $0.id == response.questionID }),
                  question.options.contains(where: { $0.id == response.optionID }),
                  selections[response.questionID] == response.optionID,
                  response.assisted == hasSupport(for: response.questionID),
                  response.answeredAt >= startedAt, response.answeredAt.timeIntervalSince1970.isFinite else { return false }
        }
        let answered = Set(responses.map(\.questionID))
        switch stage {
        case .lesson:
            guard questionIndex == 0, selections.isEmpty, answered.isEmpty else { return false }
        case .questions:
            let prior = Set(questionIDs.prefix(questionIndex))
            let visited = Set(questionIDs.prefix(questionIndex + 1))
            guard prior.isSubset(of: answered), answered.isSubset(of: visited), Set(selections.keys).isSubset(of: visited) else { return false }
        case .transfer, .completed:
            guard answered == ids, questionIndex == questionIDs.count - 1 else { return false }
        }
        if let completedAt {
            guard stage == .completed, completedAt >= startedAt, completedAt.timeIntervalSince1970.isFinite,
                  responses.allSatisfy({ $0.answeredAt <= completedAt }) else { return false }
        } else if stage == .completed { return false }
        return true
    }
}

struct GrammarReviewCard: Codable, Identifiable, Sendable {
    let id: UUID
    let lesson: GrammarLesson
    var questionIDs: [String]
    var sourceRunID: UUID
    var dueAt: Date
    var resolvedAt: Date?

    var isValid: Bool {
        lesson.isValid && Set(questionIDs).count == questionIDs.count &&
        Set(questionIDs).isSubset(of: Set(lesson.questions.map(\.id))) &&
        (resolvedAt == nil ? !questionIDs.isEmpty : questionIDs.isEmpty) &&
        dueAt.timeIntervalSince1970.isFinite && (resolvedAt?.timeIntervalSince1970.isFinite ?? true)
    }
}

enum GrammarProgress: String, Sendable {
    case notStarted, inProgress, practiced, due
    var title: String {
        switch self {
        case .notStarted: "未学"
        case .inProgress: "学习中"
        case .practiced: "已练习"
        case .due: "待复习"
        }
    }
}

struct GrammarState: Codable, Sendable {
    var runs: [GrammarRun] = []
    var reviews: [GrammarReviewCard] = []

    private enum CodingKeys: String, CodingKey { case runs, reviews }
    init() {}
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        runs = try values.decodeIfPresent([GrammarRun].self, forKey: .runs) ?? []
        reviews = try values.decodeIfPresent([GrammarReviewCard].self, forKey: .reviews) ?? []
    }

    var activeRun: GrammarRun? { runs.last { $0.completedAt == nil } }
    var activeShortRun: GrammarRun? { runs.last { $0.completedAt == nil && $0.mode == .short } }
    func run(id: UUID) -> GrammarRun? { runs.first { $0.id == id } }

    func activeMistakeReview(for lesson: GrammarLesson) -> GrammarRun? {
        let active = runs.filter {
            $0.lesson.id == lesson.id && $0.lesson.version == lesson.version &&
            $0.mode == .review && $0.completedAt == nil
        }
        if let targeted = active.last(where: { $0.reviewScope == .lessonMistakes }) { return targeted }
        guard !active.isEmpty else { return nil }
        let mistakes = Set(pendingMistakeIDs(for: lesson))
        return active.last { Set($0.questionIDs) == mistakes }
    }

    func pendingMistakeIDs(for lesson: GrammarLesson) -> [String] {
        var evidence: [String: GrammarReviewEvidence] = [:]
        for run in runs where run.lesson.id == lesson.id && run.lesson.version == lesson.version {
            guard let completion = run.completedAt else { continue }
            for response in run.responses {
                guard let question = run.lesson.questions.first(where: { $0.id == response.questionID }) else { continue }
                let wrong = response.optionID != question.correctOptionID
                // A correct answer with help neither creates nor resolves a personal mistake.
                guard wrong || !response.assisted else { continue }
                let item = GrammarReviewEvidence(answeredAt: response.answeredAt, completedAt: completion,
                                                 sourceRunID: run.id, needsReview: wrong)
                if item.shouldReplace(evidence[question.id]) { evidence[question.id] = item }
            }
        }
        return lesson.questions.map(\.id).filter { evidence[$0]?.needsReview == true }
    }
    func dueCards(at now: Date = .now) -> [GrammarReviewCard] {
        reconciledReviewCards().filter { $0.resolvedAt == nil && $0.dueAt <= now }.sorted {
            $0.dueAt == $1.dueAt ? $0.id.uuidString < $1.id.uuidString : $0.dueAt < $1.dueAt
        }
    }

    // Review cards are a cache of immutable first-answer evidence. Rebuild after a cloud
    // merge so concurrent upserts of the cache cannot erase another device's mistakes.
    mutating func reconcileReviews() { reviews = reconciledReviewCards() }

    private func reconciledReviewCards() -> [GrammarReviewCard] {
        let completed = Dictionary(grouping: runs.filter { $0.completedAt != nil }, by: { "\($0.lesson.id):\($0.lesson.version)" })
        let cached = Dictionary(grouping: reviews, by: { "\($0.lesson.id):\($0.lesson.version)" })
        return Set(completed.keys).union(cached.keys).sorted().compactMap { key in
            let history = completed[key] ?? []
            let oldCards = cached[key] ?? []
            guard let lesson = history.first?.lesson ?? oldCards.first?.lesson else { return nil }
            var evidence: [String: GrammarReviewEvidence] = [:]
            let knownRuns = Set(history.map(\.id))
            for run in history {
                guard let completion = run.completedAt else { continue }
                for response in run.responses {
                    guard let question = run.questions.first(where: { $0.id == response.questionID }) else { continue }
                    let item = GrammarReviewEvidence(
                        answeredAt: response.answeredAt, completedAt: completion, sourceRunID: run.id,
                        needsReview: response.assisted || response.optionID != question.correctOptionID
                    )
                    if item.shouldReplace(evidence[question.id]) { evidence[question.id] = item }
                }
            }
            // Older partial-sync archives can contain a card without its source run.
            // Keep that evidence until a later independent answer resolves the question.
            for card in oldCards where card.resolvedAt == nil {
                for questionID in card.questionIDs where !knownRuns.contains(card.sourceRunID) || evidence[questionID] == nil {
                    let item = GrammarReviewEvidence(answeredAt: card.dueAt, completedAt: card.dueAt,
                                                     sourceRunID: card.sourceRunID, needsReview: true)
                    if item.shouldReplace(evidence[questionID]) { evidence[questionID] = item }
                }
            }
            let hadMistake = history.contains { !$0.needsReviewQuestionIDs.isEmpty } || !oldCards.isEmpty
            guard hadMistake else { return nil }
            let questionIDs = lesson.questions.map(\.id).filter { evidence[$0]?.needsReview == true }
            let pending = questionIDs.compactMap { evidence[$0] }
            let latest = evidence.values.sorted {
                $0.completedAt == $1.completedAt ? $0.sourceRunID.uuidString < $1.sourceRunID.uuidString : $0.completedAt < $1.completedAt
            }.last
            guard let sourceID = latest?.sourceRunID ?? oldCards.first?.sourceRunID else { return nil }
            let lastDate = latest?.completedAt ?? oldCards.compactMap(\.resolvedAt).max() ?? oldCards.map(\.dueAt).max() ?? .distantPast
            let dueAt = pending.map(\.completedAt).min() ?? oldCards.map(\.dueAt).min() ?? lastDate
            let owner = history.first?.profileID ?? runs.first(where: { $0.lesson.id == lesson.id })?.profileID
            let identifier = owner.map {
                ManagedDigest.recordID(["grammar-review-v1", $0.uuidString.lowercased(), lesson.id, String(lesson.version)])
            } ?? oldCards.map(\.id).min(by: { $0.uuidString < $1.uuidString })
            guard let identifier else { return nil }
            return GrammarReviewCard(id: identifier, lesson: lesson, questionIDs: questionIDs,
                                     sourceRunID: sourceID, dueAt: dueAt, resolvedAt: questionIDs.isEmpty ? lastDate : nil)
        }
    }
    func status(for lessonID: String, at now: Date = .now) -> GrammarProgress {
        statuses(at: now)[lessonID] ?? .notStarted
    }

    func statuses(at now: Date = .now) -> [String: GrammarProgress] {
        var statuses: [String: GrammarProgress] = [:]
        for run in runs {
            if run.completedAt == nil { statuses[run.lesson.id] = .inProgress }
            else if statuses[run.lesson.id] == nil { statuses[run.lesson.id] = .practiced }
        }
        for card in dueCards(at: now) { statuses[card.lesson.id] = .due }
        return statuses
    }
    func validateForRestore(profileID: UUID) throws {
        guard Set(runs.map(\.id)).count == runs.count, Set(reviews.map(\.id)).count == reviews.count,
              runs.allSatisfy({ $0.profileID == profileID && $0.isValid }), reviews.allSatisfy(\.isValid) else {
            throw StudyStorageError.invalidSnapshot
        }
    }
}

private struct GrammarReviewEvidence {
    let answeredAt: Date
    let completedAt: Date
    let sourceRunID: UUID
    let needsReview: Bool

    func shouldReplace(_ previous: GrammarReviewEvidence?) -> Bool {
        guard let previous else { return true }
        if answeredAt != previous.answeredAt { return answeredAt > previous.answeredAt }
        // Equal-time evidence from different devices must not hide an unresolved miss.
        if needsReview != previous.needsReview { return needsReview }
        return sourceRunID.uuidString < previous.sourceRunID.uuidString
    }
}

enum GrammarError: LocalizedError {
    case unavailable, answerRequired, invalidAnswer, alreadyAnswered
    var errorDescription: String? {
        switch self {
        case .unavailable: "这项语法练习暂不可用，请返回目录重试。"
        case .answerRequired: "请先选择答案。"
        case .invalidAnswer: "答案未能保存，请重新选择。"
        case .alreadyAnswered: "首次答案已保存；可以完成后重新练习。"
        }
    }
}
