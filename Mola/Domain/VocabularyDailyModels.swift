import Foundation

enum VocabularyAccent: String, Codable, CaseIterable, Identifiable, Sendable {
    case british, american
    var id: String { rawValue }
    var label: String { self == .british ? "英式" : "美式" }
    var language: String { self == .british ? "en-GB" : "en-US" }
}

struct VocabularyPronunciation: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let accent: VocabularyAccent
    let ipa: String
    let usageIDs: [String]
    let source: String

    var displayIPA: String { "/" + ipa.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) + "/" }
}

struct VocabularyUsage: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let label: String
    let example: String
    let translation: String
    let spokenTerm: String
}

struct VocabularyChoice: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let text: String
}

struct VocabularyExercise: Codable, Equatable, Sendable {
    let usageID: String
    let prompt: String
    let choices: [VocabularyChoice]
    let answerID: String
    let explanation: String

    var isValid: Bool {
        !prompt.isEmpty && !explanation.isEmpty && choices.count >= 2
            && Set(choices.map(\.id)).count == choices.count
            && choices.contains { $0.id == answerID }
    }
}

struct VocabularyLexicalDetail: Codable, Equatable, Sendable {
    let version: Int
    let lemmaID: String
    let partOfSpeech: String
    let note: String?
    let usages: [VocabularyUsage]
    let pronunciations: [VocabularyPronunciation]
    let exercise: VocabularyExercise
    let requiresContextAudio: Bool
    let contentSource: String

    func pronunciation(accent: VocabularyAccent, usageID: String) -> VocabularyPronunciation? {
        pronunciations.first { $0.accent == accent && $0.usageIDs.contains(usageID) }
    }

    var isValid: Bool {
        let usageIDs = Set(usages.map(\.id))
        return version > 0 && !lemmaID.isEmpty && !partOfSpeech.isEmpty && !usages.isEmpty
            && usageIDs.count == usages.count && exercise.isValid && usageIDs.contains(exercise.usageID)
            && Set(pronunciations.map(\.id)).count == pronunciations.count
            && pronunciations.allSatisfy { !$0.ipa.isEmpty && !$0.usageIDs.isEmpty && Set($0.usageIDs).isSubset(of: usageIDs) }
            && usages.allSatisfy { usage in
                !usage.example.isEmpty && !usage.translation.isEmpty && !usage.spokenTerm.isEmpty
                    && (!requiresContextAudio || usage.example.range(of: usage.spokenTerm, options: .caseInsensitive) != nil)
                    && VocabularyAccent.allCases.allSatisfy { pronunciation(accent: $0, usageID: usage.id) != nil }
            }
    }
}

struct VocabularyBook: Identifiable, Sendable {
    let id: String
    let title: String
    let groupIDs: [String]
}

struct VocabularySettings: Codable, Equatable, Sendable {
    var bookID = "ielts-core-1000"
    var themeID: String?
    var dailyNewLimit = 5
    var preferredAccent = VocabularyAccent.british

    var isValid: Bool { !bookID.isEmpty && (0...30).contains(dailyNewLimit) && themeID != "" }
}

enum VocabularyCardPhase: String, Codable, Sendable { case study, recall, feedback, finished }

struct VocabularyStudyCard: Codable, Identifiable, Sendable {
    let id: UUID
    let entry: VocabularyEntry
    var isNew: Bool
    let initiallyNew: Bool?
    var usageID: String
    var phase: VocabularyCardPhase
    var selectedChoiceID: String?
    var firstAnswerID: String?
    var usedHint = false
    var requestedQuality: ReviewQuality?
    var effectiveQuality: ReviewQuality?
    var reviewedAt: Date?
    var nextReviewAt: Date?

    init(entry: VocabularyEntry, isNew: Bool) {
        id = UUID()
        self.entry = entry
        self.isNew = isNew
        initiallyNew = isNew
        usageID = entry.lexical?.usages.first?.id ?? "default"
        phase = isNew ? .study : .recall
    }

    var isCorrect: Bool { firstAnswerID != nil && firstAnswerID == entry.lexical?.exercise.answerID }
    var isValid: Bool {
        guard let lexical = entry.lexical, lexical.isValid,
              lexical.usages.contains(where: { $0.id == usageID }) else { return false }
        let choices = Set(lexical.exercise.choices.map(\.id))
        if let selectedChoiceID, !choices.contains(selectedChoiceID) { return false }
        if let firstAnswerID, !choices.contains(firstAnswerID) { return false }
        switch phase {
        case .study:
            return isNew && selectedChoiceID == nil && firstAnswerID == nil && requestedQuality == nil
                && effectiveQuality == nil && reviewedAt == nil && nextReviewAt == nil && !usedHint
        case .recall:
            return firstAnswerID == nil && requestedQuality == nil && effectiveQuality == nil
                && reviewedAt == nil && nextReviewAt == nil && !usedHint
        case .feedback:
            return (firstAnswerID != nil || usedHint) && requestedQuality == nil && effectiveQuality == nil
                && reviewedAt == nil && nextReviewAt == nil
        case .finished:
            guard let reviewedAt, let nextReviewAt else { return false }
            return (firstAnswerID != nil || usedHint) && requestedQuality != nil && effectiveQuality != nil
                && nextReviewAt > reviewedAt && ((usedHint || !isCorrect) ? effectiveQuality == .forgot : true)
        }
    }
}

struct VocabularyDailySession: Codable, Identifiable, Sendable {
    enum Mode: String, Codable, Sendable { case daily, extra, early }
    let id: UUID
    let profileID: UUID
    let startedAt: Date
    let dayStart: Date
    let dayEnd: Date
    let mode: Mode
    var cards: [VocabularyStudyCard]
    var cursor = 0
    var completedAt: Date?
    var lastPracticedAt: Date?

    var currentCard: VocabularyStudyCard? { cards.indices.contains(cursor) ? cards[cursor] : nil }
    var correct: Int { cards.filter { $0.isCorrect && !$0.usedHint }.count }
    var isValid: Bool {
        guard !cards.isEmpty && cards.count <= 5, dayStart <= startedAt && startedAt < dayEnd,
              cards.indices.contains(cursor), Set(cards.map(\.id)).count == cards.count,
              Set(cards.map { $0.entry.id }).count == cards.count,
              cards.allSatisfy(\.isValid) else { return false }
        if let completedAt {
            return completedAt >= startedAt && cursor == cards.count - 1 && cards.allSatisfy { $0.phase == .finished }
        }
        return cards.prefix(cursor).allSatisfy { $0.phase == .finished }
            && cards[cursor].phase != .finished
            && cards.dropFirst(cursor + 1).allSatisfy { $0.phase == .finished || $0.phase == ($0.isNew ? .study : .recall) }
    }
}

struct VocabularyMemory: Codable, Sendable {
    let entryID: String
    let profileID: UUID
    var entry: VocabularyEntry
    let queuedAt: Date
    var introducedAt: Date?
    var legacyExposureAt: Date?
    var legacySourceRunID: UUID?
    var lastReviewedAt: Date?
    var dueAt: Date
    var stabilityDays = 1.0
    var difficulty = 5.0
    var reviewCount = 0
    var lapses = 0
    var lastEventID: UUID?

    var hasBeenIntroduced: Bool { introducedAt != nil || legacyExposureAt != nil }

    var isValid: Bool {
        entryID == entry.id && entry.lexical?.isValid == true && dueAt.timeIntervalSince1970.isFinite
            && stabilityDays.isFinite && (0.01...365).contains(stabilityDays)
            && difficulty.isFinite && (1...10).contains(difficulty)
            && reviewCount >= 0 && lapses >= 0 && lapses <= reviewCount
            && ((legacyExposureAt == nil) == (legacySourceRunID == nil))
            && ((reviewCount == 0 && introducedAt == nil && lastReviewedAt == nil && lastEventID == nil)
                || (reviewCount > 0 && introducedAt != nil && lastReviewedAt != nil && lastEventID != nil
                    && introducedAt! <= lastReviewedAt! && dueAt > lastReviewedAt!))
    }
}

struct VocabularyReviewEvent: Codable, Identifiable, Sendable {
    let id: UUID
    let profileID: UUID
    let sessionID: UUID
    let cardID: UUID
    let entryID: String
    let firstAnswerID: String?
    let correct: Bool
    let usedHint: Bool
    let requestedQuality: ReviewQuality
    let effectiveQuality: ReviewQuality
    let reviewedAt: Date
    let nextReviewAt: Date
    let elapsedDays: Double
    let stabilityDays: Double
    let schedulerVersion: Int
    let isEarly: Bool

    var isValid: Bool {
        !entryID.isEmpty && nextReviewAt > reviewedAt && elapsedDays.isFinite && elapsedDays >= 0
            && stabilityDays.isFinite && (0.01...365).contains(stabilityDays) && schedulerVersion == 1
            && ((!correct || usedHint) ? effectiveQuality == .forgot : true)
    }
}

/// A bounded, transparent heuristic. This is not FSRS or a fitted personal forgetting model.
enum VocabularyScheduler {
    static let version = 1

    static func apply(_ quality: ReviewQuality, to memory: inout VocabularyMemory, at now: Date, eventID: UUID) {
        let date = max(now, memory.lastReviewedAt ?? memory.queuedAt)
        let elapsed = memory.lastReviewedAt.map { max(0, date.timeIntervalSince($0) / 86_400) } ?? 0
        let old = memory.stabilityDays
        let wasNew = memory.reviewCount == 0
        let elapsedRatio = min(2, elapsed / max(old, 0.1))
        let growthWeight = min(1, elapsedRatio)
        var interval: Double
        switch quality {
        case .forgot:
            memory.difficulty = min(10, memory.difficulty + 0.8)
            // Relearning a lapsed mature item must not jump back to a months-long interval.
            memory.stabilityDays = max(0.25, min(1, old * 0.35))
            memory.lapses += 1
            interval = 10 * 60
        case .hard:
            memory.difficulty = min(10, memory.difficulty + 0.3)
            memory.stabilityDays = wasNew ? 0.5 : max(0.5, old * (0.8 + 0.25 * growthWeight))
            interval = memory.stabilityDays * 86_400
        case .remembered, .easy:
            let easy = quality == .easy
            memory.difficulty = max(1, memory.difficulty - (easy ? 0.4 : 0.15))
            let gain = (easy ? 1.4 : 0.85) + (10 - memory.difficulty) * 0.06
            memory.stabilityDays = wasNew ? (easy ? 3 : 1) : old * (1 + gain * growthWeight) + min(elapsed, old * 2) * 0.1
            interval = memory.stabilityDays * 86_400
        }
        memory.stabilityDays = min(365, max(0.25, memory.stabilityDays))
        interval = min(365 * 86_400, max(600, interval))
        memory.introducedAt = memory.introducedAt ?? date
        memory.lastReviewedAt = date
        memory.reviewCount += 1
        memory.lastEventID = eventID
        memory.dueAt = date.addingTimeInterval(interval)
    }
}
