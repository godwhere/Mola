import Foundation

enum LearningCatalog {
    static let lessonID = LessonRun.correctionID
    static let lessonVersion = 1
    static let lessonTitle = "听懂改口后的信息"
    static let unitTitle = "听出真正的信息"
    static let sourceName = "雅思魔啦 · 自编练习"

    static let primary = ListeningMaterial(
        id: "lecture-change", version: 1, title: "讲座改期", subtitle: "辨认最终确认的日期",
        audioName: "lecture-change", duration: 4.772666667,
        segments: [.init(id: "lecture", start: 0.000000000, end: 4.572666667,
                         text: "I thought the lecture was on Thursday, but it's been moved to Friday.")],
        questions: [
            choice("lecture-day", "讲座最后安排在哪一天？",
                   ["Thursday", "Friday", "Saturday"], correct: "Friday", segment: "lecture",
                   explanation: "Thursday 是原计划。moved to Friday 明确了最后确定的日期。"),
            choice("lecture-signal", "哪一段表示原安排发生了变化？",
                   ["I thought", "the lecture", "moved to"], correct: "moved to", segment: "lecture",
                   explanation: "moved to 指向改过后的安排；but 提示后面要对前面的信息做修正。"),
            choice("lecture-old-day", "说话者原本以为讲座在什么时候？",
                   ["Thursday", "Friday", "Saturday"], correct: "Thursday", segment: "lecture",
                   explanation: "I thought 意为“我原本以为”，引出旧安排 Thursday。"),
            choice("lecture-confirmed", "如果表格问的是最新日期，应填什么？",
                   ["Thursday", "Friday", "Both days"], correct: "Friday", segment: "lecture",
                   explanation: "题目问最终安排。Friday 是说话者确认的新日期。")
        ]
    )

    static let transfers = [
        ListeningMaterial(
            id: "meeting-change", version: 1, title: "见面地点变更", subtitle: "识别临时变更的地点",
            audioName: "meeting-change", duration: 6.671333333,
            segments: [.init(id: "meeting", start: 0.000000000, end: 6.471333333,
                             text: "We were going to meet in the library, but it closes early today, so let's meet at the café instead.")],
            questions: [
                choice("meeting-place", "Where will they meet?",
                       ["the library", "the café", "the station"], correct: "the café", segment: "meeting",
                       explanation: "图书馆提前关门，instead 引出替代地点 the café。")
            ]
        ),
        ListeningMaterial(
            id: "coach-change", version: 1, title: "客车调整", subtitle: "辨认广播更新后的时间",
            audioName: "coach-change", duration: 6.179333333,
            segments: [.init(id: "coach", start: 0.000000000, end: 5.979333333,
                             text: "The coach was due at half past nine, but the driver has called. It will now leave at ten o'clock.")],
            questions: [
                choice("coach-time", "When will the coach leave now?",
                       ["9:00", "9:30", "10:00"], correct: "10:00", segment: "coach",
                       explanation: "half past nine 是原定时间。will now leave 引出新的出发时间 ten o'clock。")
            ]
        )
    ]

    static let workshop = ListeningMaterial(
        id: "campus-workshop", version: 1, title: "校园活动安排", subtitle: "摄影工作坊 · 改口与关键信息",
        audioName: "campus-workshop", duration: 18.795208333,
        segments: [
            .init(id: "intro", start: 0.000000000, end: 3.665291667, text: "Hello, I'm calling about Saturday's photography workshop."),
            .init(id: "studio", start: 3.865291667, end: 9.941250000, text: "We originally booked Studio Three, but it's being painted, so please go to Studio Five instead."),
            .init(id: "time", start: 10.141250000, end: 13.935916667, text: "The workshop begins at eleven and finishes at twelve thirty."),
            .init(id: "supplies", start: 14.135916667, end: 18.595208333, text: "Bring a notebook, please. The photography club will provide the cameras.")
        ],
        questions: [
            choice("workshop-studio", "Which studio will the workshop use?",
                   ["Studio Three", "Studio Five", "Studio Eleven"], correct: "Studio Five", segment: "studio",
                   explanation: "Studio Three 正在粉刷。please go to Studio Five instead 明确了新的教室。"),
            LearningQuestion(
                id: "workshop-time", version: 1, ruleVersion: 1,
                prompt: "The workshop begins at ___.", instruction: "WRITE ONE WORD OR A NUMBER",
                options: [], rule: .text(accepted: ["eleven", "11", "11:00"], caseSensitive: false, maximumWords: 1),
                explanation: "begins at eleven 是开始时间；twelve thirty 是结束时间。", segmentID: "time",
                misconception: "混淆开始与结束时间"
            ),
            LearningQuestion(
                id: "workshop-bring", version: 1, ruleVersion: 1,
                prompt: "What should you bring?", instruction: "WRITE ONE WORD ONLY",
                options: [], rule: .text(accepted: ["notebook"], caseSensitive: false, maximumWords: 1),
                explanation: "听到 Bring a notebook；cameras 由社团提供。", segmentID: "supplies",
                misconception: "混淆需要携带与已提供的物品"
            )
        ]
    )

    static var professionalMaterials: [ListeningMaterial] { [workshop] + transfers }

    static func choice(
        _ id: String, _ prompt: String, _ options: [String], correct: String, segment: String, explanation: String,
        misconception: String = "原安排与最终安排混淆"
    ) -> LearningQuestion {
        LearningQuestion(
            id: id, version: 1, ruleVersion: 1, prompt: prompt, instruction: nil,
            options: options.map { .init(id: $0, text: $0) }, rule: .choice(correctID: correct),
            explanation: explanation, segmentID: segment, misconception: misconception
        )
    }
}
