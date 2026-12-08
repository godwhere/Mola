import Foundation

enum SpeakingDifficulty: String, CaseIterable, Identifiable, Sendable {
    case starter = "入门"
    case standard = "进阶"
    case challenge = "挑战"

    var id: Self { self }
}

struct SpeakingExpressionTip: Identifiable, Sendable {
    let text: String
    let meaning: String
    let example: String

    var id: String { text }
    var reviewNote: String { "\(meaning)\n\(example)" }
}

struct SpeakingTask: Identifiable, Sendable {
    let cue: SpeakingCue
    let kind: SpeakingTaskKind
    let difficulty: SpeakingDifficulty
    var tips: [SpeakingExpressionTip] = []

    var id: String { cue.id }
    var questionCount: Int { kind.isQuestionSet ? cue.points.count : 1 }
    var estimatedMinutes: Int { kind == .part3 ? 5 : kind == .part2 ? 3 : 2 }
    var recordingLimit: TimeInterval { kind.recordingLimit }
    var sourceName: String { ImportedLearningCatalog.source(for: id) ?? SpeakingCatalog.source }
}

enum SpeakingCatalog {
    static let source = "雅思魔啦自编"

    static let shortTasks = [
        short("morning", "早上先做什么", "What is one thing you usually do in the morning?", tips: [
            .init(text: "the first thing I do", meaning: "我做的第一件事",
                  example: "The first thing I do is open the window."),
            .init(text: "it helps me", meaning: "这帮助我做某事",
                  example: "It helps me feel more awake.")
        ]),
        short("neighborhood", "常去的地方", "Where do you like to spend time in your neighborhood?", tips: [
            .init(text: "a short walk from", meaning: "离某地只有几步路",
                  example: "The park is a short walk from my apartment."),
            .init(text: "what I like most is", meaning: "我最喜欢的是",
                  example: "What I like most is how quiet it is after work.")
        ]),
        short("small-change", "最近的小改变", "What small change has made your day easier recently?", tips: [
            .init(text: "I started to", meaning: "我开始做某事",
                  example: "I started to put my bag by the door at night."),
            .init(text: "as a result", meaning: "结果是",
                  example: "As a result, I can leave home a little earlier.")
        ])
    ]

    static let part1Tasks = [
        part1("weekends", "周末安排", .starter, [
            "What do you usually do on Saturday mornings?",
            "Do you prefer making weekend plans early or deciding on the day?",
            "How have your weekends changed in the past few years?"
        ]),
        part1("messages", "日常沟通", .standard, [
            "When do you prefer sending a message to making a phone call?",
            "Who do you usually share good news with first?",
            "Is it easier for you to explain a difficult idea in writing or in person?"
        ]),
        part1("public-places", "公共空间", .standard, [
            "What public place do you visit most often near your home?",
            "What makes that place comfortable to spend time in?",
            "Do you think your area has enough places for people to meet?",
            "What one improvement would you make to a public place near you?"
        ]),
        part1("handmade", "自己动手", .starter, [
            "What is something you prefer to make yourself?",
            "Did anyone teach you how to make things when you were younger?",
            "What would you like to learn to repair?"
        ])
    ] + ImportedLearningCatalog.speaking.filter { $0.kind == .part1 }

    static let part2Tasks = [
        SpeakingTask(cue: .learningASkill, kind: .part2, difficulty: .starter),
        part2("quiet-corner", "安静的一角", .starter, "Describe a quiet place you go to when you want to think.", [
            "where it is", "when you go there", "what you usually do there", "why it helps you think"
        ]),
        part2("borrowed-item", "借来的物品", .starter, "Describe an item you borrowed that was useful to you.", [
            "what the item was", "who lent it to you", "what you used it for", "how you returned it"
        ]),
        part2("arrived-too-early", "一次提前到达", .starter, "Describe a time you arrived earlier than you needed to.", [
            "where you were going", "why you arrived early", "what you did while waiting", "how you felt about the extra time"
        ]),
        part2("group-choice", "团队做决定", .standard, "Describe a decision you made with a group of people.", [
            "who was in the group", "what you needed to decide", "how you reached an agreement", "what you learned about working together"
        ]),
        part2("unexpected-helper", "意外的帮助", .starter, "Describe a person who helped you solve an everyday problem.", [
            "who the person was", "what problem you had", "what they did to help", "how the experience affected you"
        ]),
        part2("explaining-rule", "解释一条规则", .standard, "Describe a rule or set of instructions you explained to someone.", [
            "who you explained it to", "what the instructions were for", "how you made them clear", "how you knew the person understood"
        ]),
        part2("repaired-item", "修好一件东西", .starter, "Describe a time you fixed something instead of replacing it.", [
            "what was broken", "why you wanted to repair it", "how you fixed it", "what happened after the repair"
        ]),
        part2("unexpected-route", "换一条路", .starter, "Describe a journey on which you took a different route than usual.", [
            "where you needed to go", "why you changed your route", "what you noticed along the way", "whether you would take that route again"
        ]),
        part2("better-explanation", "更清楚的讲解", .standard, "Describe an explanation that changed how you understood a difficult subject.", [
            "what the subject was", "where you heard or read the explanation", "what made it clear", "how you used the new understanding"
        ]),
        part2("public-change", "公共场所的变化", .standard, "Describe a change you noticed in a public place.", [
            "where the place is", "what had changed", "how different people used it after the change", "what you thought about the change"
        ]),
        part2("saved-time", "省下时间的方法", .starter, "Describe a habit that saves you time.", [
            "what the habit is", "when you started it", "how you use the time you save", "why the habit is easy or difficult to keep"
        ]),
        part2("useful-opinion", "有用的不同意见", .challenge, "Describe a time that hearing a different opinion helped you.", [
            "what you originally thought", "who offered a different view", "why the view was worth considering", "how it influenced what you did next"
        ]),
        part2("taking-care", "照料某件事物", .standard, "Describe something you have taken care of over a period of time.", [
            "what you looked after", "how you organized the work", "what was harder than you expected", "what you learned about responsibility"
        ]),
        part2("clearer-system", "改善日常流程", .challenge, "Describe a way you made a repeated task easier for other people.", [
            "what the task was", "what caused difficulty", "how you changed the process", "how you knew your change helped"
        ]),
        part2("local-tradition", "一项地方习惯", .standard, "Describe a local tradition you would like a visitor to experience.", [
            "where and when it takes place", "what people do", "how you learned about it", "why you would recommend it"
        ]),
        part2("worth-the-wait", "值得等待的一件事", .standard, "Describe an experience you had to wait for.", [
            "what you were waiting for", "why it took time", "how you spent the waiting period", "whether the experience met your expectations"
        ]),
        part2("same-aim", "不同方式的合作", .challenge, "Describe a time you worked with someone who had a very different way of doing things.", [
            "what you were trying to achieve", "how your approaches differed", "what you changed to work together", "what you would do in a similar situation now"
        ]),
        part2("accessible-event", "更容易参与的活动", .challenge, "Describe an event that went out of its way to make people feel welcome.", [
            "what the event was", "who was invited", "what the organizers did", "why their choices mattered to visitors"
        ]),
        part2("useful-limit", "帮助你专注的限制", .challenge, "Describe a limit that helped you make better use of your time or resources.", [
            "what the limit was", "why it was introduced", "how you adjusted to it", "whether you would choose a similar limit again"
        ])
    ] + ImportedLearningCatalog.speaking.filter { $0.kind == .part2 }

    static let part3Tasks = ImportedLearningCatalog.speaking.filter { $0.kind == .part3 }

    static func task(id: String, version: Int, kind: SpeakingTaskKind) -> SpeakingTask? {
        let tasks: [SpeakingTask] = switch kind {
        case .short: shortTasks
        case .part1: part1Tasks
        case .part2: part2Tasks
        case .part3: part3Tasks
        }
        return tasks.first { $0.id == id && $0.cue.version == version }
    }

    static func unfinishedTest(in state: SpeakingState) -> (cue: SpeakingCue, context: SpeakingTaskContext)? {
        guard state.hasUnfinishedTest else { return nil }
        if let recording = state.pendingRecording, let context = recording.context, context.entry == .test {
            return (recording.cue, context)
        }
        for tasks in [part1Tasks, part2Tasks, part3Tasks] {
            for task in tasks {
                let context = SpeakingTaskContext(kind: task.kind, entry: .test)
                if state.draft(for: task.cue, context: context).isUnfinished {
                    return (task.cue, context)
                }
            }
        }
        return nil
    }

    static func shortTask(matching cue: SpeakingCue) -> SpeakingTask? {
        shortTasks.first { $0.cue.id == cue.id && $0.cue.version == cue.version }
    }

    private static func short(_ id: String, _ title: String, _ question: String, tips: [SpeakingExpressionTip]) -> SpeakingTask {
        SpeakingTask(cue: SpeakingCue(id: "speaking-short-\(id)", version: 1, title: title, prompt: question, points: []),
                     kind: .short, difficulty: .starter, tips: tips)
    }

    private static func part1(
        _ id: String, _ title: String, _ difficulty: SpeakingDifficulty, _ questions: [String]
    ) -> SpeakingTask {
        SpeakingTask(cue: SpeakingCue(id: "speaking-part1-\(id)", version: 1, title: title,
                                     prompt: "Answer the questions in order.", points: questions),
                     kind: .part1, difficulty: difficulty)
    }

    private static func part2(
        _ id: String, _ title: String, _ difficulty: SpeakingDifficulty, _ prompt: String, _ points: [String]
    ) -> SpeakingTask {
        SpeakingTask(cue: SpeakingCue(id: "speaking-part2-\(id)", version: 1, title: title, prompt: prompt, points: points),
                     kind: .part2, difficulty: difficulty)
    }
}
