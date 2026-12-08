import Foundation

struct StudyState: Codable, Sendable {
    var profile = StudyProfile()
    var learning = LearningState()
    var speaking = SpeakingState()
    var resources = ResourceState()
    var vocabulary = VocabularyState()
    var reading = ReadingState()
    var writing = WritingState()
    var grammar = GrammarState()
    var articles = ArticleState()
    var daily = DailyLearningState()
    var activity: [StudyActivity] = []
    var managedSync: ManagedSyncArchive?
    var localSequence: Int?
    var personalMigration: PersonalMigration?

    private enum CodingKeys: String, CodingKey {
        case profile, learning, speaking, resources, vocabulary, reading, writing, grammar, articles, daily, activity, managedSync, localSequence, personalMigration
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        profile = try container.decode(StudyProfile.self, forKey: .profile)
        learning = try container.decode(LearningState.self, forKey: .learning)
        speaking = try container.decode(SpeakingState.self, forKey: .speaking)
        resources = try container.decode(ResourceState.self, forKey: .resources)
        activity = try container.decode([StudyActivity].self, forKey: .activity)
        vocabulary = try container.decodeIfPresent(VocabularyState.self, forKey: .vocabulary) ?? VocabularyState()
        reading = try container.decodeIfPresent(ReadingState.self, forKey: .reading) ?? ReadingState()
        writing = try container.decodeIfPresent(WritingState.self, forKey: .writing) ?? WritingState()
        grammar = try container.decodeIfPresent(GrammarState.self, forKey: .grammar) ?? GrammarState()
        articles = try container.decodeIfPresent(ArticleState.self, forKey: .articles) ?? ArticleState()
        daily = try container.decodeIfPresent(DailyLearningState.self, forKey: .daily) ?? DailyLearningState()
        managedSync = try container.decodeIfPresent(ManagedSyncArchive.self, forKey: .managedSync)
        localSequence = try container.decodeIfPresent(Int.self, forKey: .localSequence)
        personalMigration = try container.decodeIfPresent(PersonalMigration.self, forKey: .personalMigration)
    }

    func validateForRestore() throws {
        let bands = [profile.targetBand, profile.listeningBand, profile.speakingBand, profile.readingBand, profile.writingBand]
            .compactMap { $0 }
        let schedules = [profile.schedule, profile.pendingSchedule?.schedule].compactMap { $0 }
        guard (1...180).contains(profile.dailyMinutes),
              profile.preferredTab == .learn || profile.preferredTab == .professional,
              (0..<24).contains(profile.reminderHour),
              (0..<60).contains(profile.reminderMinute),
              bands.allSatisfy({ (0.5...9).contains($0) && ($0 * 2).rounded() == $0 * 2 }),
              schedules.allSatisfy(\.isValid),
              Set(activity.map(\.id)).count == activity.count else {
            throw StudyStorageError.invalidSnapshot
        }
        try learning.validateForRestore(profileID: profile.id)
        try vocabulary.validateForRestore(profileID: profile.id)
        try reading.validateForRestore(profileID: profile.id)
        try writing.validateForRestore(profileID: profile.id)
        try grammar.validateForRestore(profileID: profile.id)
        try articles.validateForRestore(profileID: profile.id)
    }
}

struct StudyProfile: Codable, Sendable {
    var id = UUID()
    var isConfigured = false
    var dailyMinutes = 10
    var targetBand: Double?
    var listeningBand: Double?
    var speakingBand: Double?
    var readingBand: Double?
    var writingBand: Double?
    var examDate: Date?
    var preferredTab = StudyTab.learn
    var remindersEnabled = false
    var reminderHour = 20
    var reminderMinute = 30

    private(set) var schedule = StudySchedule()
    private(set) var pendingSchedule: ScheduledStudyChange?

    var timeZoneID: String { schedule(at: .now).timeZoneID }

    func schedule(at date: Date) -> StudySchedule {
        guard let pendingSchedule, date >= pendingSchedule.effectiveAt else { return schedule }
        return pendingSchedule.schedule
    }

    mutating func changeSchedule(to proposed: StudySchedule, at date: Date) {
        let current = schedule(at: date)
        schedule = current
        guard proposed != current,
              let day = current.calendar.dateInterval(of: .day, for: date) else {
            pendingSchedule = nil
            return
        }
        // Keep the current learning day intact when the learner changes its boundaries.
        pendingSchedule = ScheduledStudyChange(schedule: proposed, effectiveAt: day.end)
    }
}

struct StudySchedule: Codable, Equatable, Sendable {
    var timeZoneID = TimeZone.current.identifier
    var days = [2, 3, 4, 5, 6]

    var isValid: Bool {
        TimeZone(identifier: timeZoneID) != nil && !days.isEmpty
            && Set(days).count == days.count && days.allSatisfy { (1...7).contains($0) }
    }

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZoneID) ?? .gmt
        return calendar
    }
}

struct ScheduledStudyChange: Codable, Sendable {
    let schedule: StudySchedule
    let effectiveAt: Date
}

enum StudyTab: String, Codable, CaseIterable, Sendable {
    case learn, professional, daily, profile
}

struct StudyActivity: Identifiable, Codable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case lesson, vocabulary, grammar, articleReading, articleAloud, listening, reading, writing, speaking, review

        var title: String {
            switch self {
            case .lesson: "微课"
            case .vocabulary: "词汇"
            case .grammar: "语法"
            case .articleReading: "文章阅读"
            case .articleAloud: "文章朗读"
            case .listening: "听力"
            case .reading: "阅读"
            case .writing: "写作"
            case .speaking: "口语"
            case .review: "复习"
            }
        }
    }

    enum Context: String, Codable, CaseIterable, Sendable {
        case learning, foundation, test, practice, review

        var title: String {
            switch self {
            case .learning: "日常短练"
            case .foundation: "基础学习"
            case .test: "专项测试"
            case .practice: "专项练习"
            case .review: "复盘"
            }
        }
    }

    let id: UUID
    let kind: Kind
    let title: String
    let detail: String
    let date: Date
    let context: Context?

    var scope: Context {
        if let context { return context }
        switch kind {
        case .lesson, .vocabulary: return .learning
        case .grammar, .articleReading, .articleAloud: return .foundation
        case .listening, .reading, .writing, .speaking: return .practice
        case .review: return .review
        }
    }

    init(id: UUID = UUID(), kind: Kind, title: String, detail: String, date: Date = .now, context: Context? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.date = date
        self.context = context
    }
}
