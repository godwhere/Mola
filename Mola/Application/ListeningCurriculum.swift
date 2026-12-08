import Foundation

struct ListeningLesson: Identifiable, Sendable {
    let skill: ListeningSkill
    let title: String
    let objective: String
    let guidance: String
    let minutes: Int
    let primary: ListeningMaterial
    let transfers: [ListeningMaterial]
    let version = 1

    var id: String { "academic.listening.\(skill.rawValue)" }
}

extension LearningCatalog {
    static let lessons: [ListeningLesson] = [
        .init(
            skill: .correction, title: lessonTitle, objective: "听到两种安排，找出最后确定的那个。",
            guidance: "先听清原安排，再留意 but、now 或 instead 后说话人确认的信息。",
            minutes: 3, primary: primary, transfers: transfers
        ),
        .init(
            skill: .denial, title: "听清哪些信息被否定", objective: "遇到 don't 或 isn't 时，排除已经否定的选项。",
            guidance: "先划掉 don't 或 isn't 否定的东西，接着找说话人给出的实际安排。",
            minutes: 2,
            primary: BuiltInListeningClip.denialParcel.material(
                title: "送达包裹", subtitle: "排除禁止放置的位置",
                questions: [choice("denial-parcel-place", "Where should the parcel be left?",
                    ["By the front door", "With the receptionist", "In the car"], correct: "With the receptionist", segment: "s1",
                    explanation: "don't put the parcel by the front door 排除了前门，leave it with the receptionist 指向接待员。",
                    misconception: "选了已被否定的位置")]
            ),
            transfers: [BuiltInListeningClip.denialPool.material(
                title: "游泳课在哪里", subtitle: "排除关闭的场地",
                questions: [choice("denial-pool-place", "Where is the swimming lesson?",
                    ["The outdoor pool", "The indoor pool", "The sports hall"], correct: "The indoor pool", segment: "s1",
                    explanation: "isn't open 表示室外池关闭。游泳课在 the indoor pool。",
                    misconception: "忽略了否定信号")]
            )]
        ),
        .init(
            skill: .time, title: "把听到的时间写出来", objective: "听到两个时间时，把正确的活动和时间配对。",
            guidance: "a quarter to nine 表示九点差十五分，也就是八点四十五。先确定题目所问的活动。",
            minutes: 3,
            primary: BuiltInListeningClip.timeGarden.material(
                title: "导览几点开始", subtitle: "区分两个活动的时间",
                questions: [fill("time-garden-start", "The guided garden tour starts at ___.", "WRITE A TIME, e.g. 8:30",
                    ["8:45", "08:45"], words: 1, segment: "s1",
                    explanation: "咖啡馆八点一刻开门。导览是 a quarter to nine，八点四十五。",
                    misconception: "混淆活动或时间表达")]
            ),
            transfers: [BuiltInListeningClip.timeFerry.material(
                title: "渡船的出发时间", subtitle: "听懂 half past",
                questions: [fill("time-ferry-departure", "The ferry leaves at ___.", "WRITE A TIME, e.g. 2:15",
                    ["2:30", "02:30", "14:30"], words: 1, segment: "s1",
                    explanation: "twenty past two 是停止检票时间。发船时间 half past two 是下午两点半。",
                    misconception: "把停止检票时间当成出发时间")]
            )]
        ),
        .init(
            skill: .paraphrase, title: "听出意思相同的表达", objective: "把选项里的改写与音频中的意思对应起来。",
            guidance: "题目可能换词表达同一个动作。reserve a place 与 book a place 都表示预留名额。",
            minutes: 2,
            primary: BuiltInListeningClip.paraphraseCycle.material(
                title: "骑行名额", subtitle: "匹配 reserve 和 book",
                questions: [choice("paraphrase-cycle-booking", "What must riders do by Friday?",
                    ["Bring their own bicycle", "Book a place in advance", "Complete the tour"],
                    correct: "Book a place in advance", segment: "s1",
                    explanation: "reserve a place 指预留名额，与 book a place in advance 对应。",
                    misconception: "没有识别动作的同义改写")]
            ),
            transfers: [BuiltInListeningClip.paraphraseWalk.material(
                title: "步行导览的费用", subtitle: "匹配票价信息",
                questions: [choice("paraphrase-walk-cost", "The guided walk is...",
                    ["included in the ticket", "charged separately", "available to members only"],
                    correct: "included in the ticket", segment: "s1",
                    explanation: "covers 和 no additional charge 都支持票价包含步行导览。",
                    misconception: "忽略费用的改写表达")]
            )]
        ),
        .init(
            skill: .plural, title: "听准数量与复数词尾", objective: "用数量帮助辨音，再把听到的词尾写完整。",
            guidance: "听到 four 后留意 brushes 最后的音节。填空时名词词尾是答案的一部分。",
            minutes: 3,
            primary: BuiltInListeningClip.pluralStudio.material(
                title: "工作室用具", subtitle: "听出 brushes 的词尾",
                questions: [fill("plural-studio-tools", "Each group needs four ___.", "WRITE ONE WORD ONLY",
                    ["brushes"], words: 1, segment: "s1", explanation: "four brushes 读出了复数词尾。填写 brushes。",
                    misconception: "遗漏复数词尾")]
            ),
            transfers: [BuiltInListeningClip.pluralTorch.material(
                title: "手电筒的电池", subtitle: "听准 batteries",
                questions: [fill("plural-torch-tools", "Please bring two ___.", "WRITE ONE WORD ONLY",
                    ["batteries"], words: 1, segment: "s1", explanation: "two batteries 是需要带的东西。battery 的复数拼写为 batteries。",
                    misconception: "复数的发音或拼写有误")]
            )]
        ),
        .init(
            skill: .mixed, title: "社区活动综合复测", objective: "一次播放五条新通知，检验改口、否定、时间、同义和复数词尾。",
            guidance: "提交后查看逐题证据，可收藏想再听的题目。",
            minutes: 5,
            primary: BuiltInListeningClip.mixedCommunity.material(
                title: "社区活动简讯", subtitle: "综合五种关键信息",
                questions: [
                    choice("mixed-sale-day", "When is the book sale now?", ["Thursday", "Friday", "Saturday"],
                           correct: "Saturday", segment: "s1", explanation: "moved to Saturday 明确了最后确定的日期。"),
                    choice("mixed-locker-location", "Where can you leave your bag?", ["In the hallway", "In the entrance lockers", "In the bookshop"],
                           correct: "In the entrance lockers", segment: "s2", explanation: "don't leave your bag in the hallway 排除了走廊。可以放在入口旁的储物柜。",
                           misconception: "忽略了否定信号"),
                    fill("mixed-story-time", "The story hour starts at ___.", "WRITE A TIME, e.g. 9:30",
                         ["10:40"], words: 1, segment: "s3", explanation: "twenty to eleven 是十一点差二十分，也就是十点四十。",
                         misconception: "把 to 听成 past"),
                    choice("mixed-fee", "Which is included in the workshop fee?", ["Lunch", "Travel", "Class materials"],
                           correct: "Class materials", segment: "s4", explanation: "covers the materials 与材料费已包含同义。",
                           misconception: "未识别包含费用的表达"),
                    fill("mixed-table-supplies", "Put three ___ on each table.", "WRITE ONE WORD ONLY",
                         ["rulers"], words: 1, segment: "s5", explanation: "three rulers 后才提到 one pencil。rulers 须保留复数词尾。",
                         misconception: "数量、物品或词尾没有配对")
                ]
            ),
            transfers: []
        )
    ]

    static func lesson(id: String) -> ListeningLesson? { lessons.first { $0.id == id } }

    static let listeningTests: [ListeningTest] = [
        .init(material: workshop, rules: .init(version: 1, durationSeconds: 120, difficulty: .foundation,
                                              skills: [.correction, .time])),
        .init(material: libraryTest, rules: .init(version: 1, durationSeconds: 180, difficulty: .foundation,
                                                 skills: [.denial, .correction, .time, .paraphrase])),
        .init(material: wetlandTest, rules: .init(version: 1, durationSeconds: 180, difficulty: .standard,
                                                  skills: [.correction, .denial, .time, .paraphrase, .plural, .mixed]))
    ] + ImportedLearningCatalog.listening

    static var allMaterials: [ListeningMaterial] {
        lessons.flatMap { [$0.primary] + $0.transfers } + listeningTests.map(\.material)
    }

    private static let libraryTest = BuiltInListeningClip.libraryTest.material(
        title: "图书馆志愿者报名", subtitle: "电话问询 · 班次和报到信息",
        questions: [
            choice("library-day", "Which day has an available shift?", ["Monday", "Wednesday", "Friday"],
                   correct: "Wednesday", segment: "s3", explanation: "Monday is full。周三还有名额，周五是发邮件的最后期限。"),
            fill("library-room", "Meet in the ___ room.", "WRITE ONE WORD ONLY",
                 ["sorting"], words: 1, segment: "s3", explanation: "sorting room 在服务台后面；main desk 只是用来定位的参照。",
                 misconception: "把参照地点当作集合地点"),
            fill("library-arrival", "Volunteers should arrive at ___.", "WRITE A TIME, e.g. 8:15",
                 ["10:15"], words: 1, segment: "s5", explanation: "should arrive at ten fifteen 明确给出报到时间十点十五。",
                 misconception: "到达时间听写不准"),
            choice("library-bring", "What must volunteers bring?", ["An apron", "A pen", "A photo ID"],
                   correct: "A photo ID", segment: "s5", explanation: "Bring a photo ID；围裙和笔都由图书馆提供。",
                   misconception: "混淆自带与已提供的物品"),
            fill("library-bike", "Use the bike rack at the ___ entrance.", "WRITE ONE WORD ONLY",
                 ["south"], words: 1, segment: "s7", explanation: "instead 后要求使用南门旁的自行车架。",
                 misconception: "沿用了被替换的停车位置"),
            fill("library-deadline", "Email the library before ___.", "WRITE ONE WORD ONLY",
                 ["Friday"], words: 1, segment: "s8", explanation: "send us an email before Friday 给出报名截止时间。",
                 misconception: "混淆班次与报名期限")
        ]
    )

    private static let wetlandTest = BuiltInListeningClip.wetlandTest.material(
        title: "湿地调查行前说明", subtitle: "群体通知 · 集合、路线与装备",
        questions: [
            choice("wetland-meet", "Where should the group meet?", ["At the main gate", "At the greenhouse", "At the service shed"],
                   correct: "At the greenhouse", segment: "s2", explanation: "大门上锁维修。Please go to the greenhouse 给出调整后的集合点。"),
            fill("wetland-code", "The door code is ___.", "WRITE FOUR DIGITS",
                 ["7042"], words: 1, segment: "s3", explanation: "依次听到 seven, zero, four, two，所以是 7042。",
                 misconception: "数字听写顺序有误"),
            choice("wetland-water", "Where can the group get drinking water?", ["At the main entrance", "At the top of the hill", "At the greenhouse"],
                   correct: "At the top of the hill", segment: "s4", explanation: "drinking water at the top of the hill。入口处是厕所。",
                   misconception: "设施与地点配对错误"),
            fill("wetland-path", "Follow the ___ path after the break.", "WRITE ONE WORD ONLY",
                 ["gravel"], words: 1, segment: "s5", explanation: "follow the gravel path；铺装路专供送货车辆使用。",
                 misconception: "混淆可用与受限路线"),
            fill("wetland-equipment", "You can borrow a pair of ___.", "WRITE ONE WORD ONLY",
                 ["binoculars"], words: 1, segment: "s6", explanation: "听到 a pair of binoculars。binoculars 是双筒望远镜的复数形式。",
                 misconception: "遗漏复数词尾"),
            fill("wetland-return", "Return the binoculars by ___.", "WRITE A TIME, e.g. 3:30",
                 ["4:45", "04:45", "16:45"], words: 1, segment: "s6", explanation: "a quarter to five 是五点差十五分，即四点四十五。",
                 misconception: "误解时间的相对表达"),
            choice("wetland-weather", "What would cause the survey to be called off?", ["Light rain", "A thunderstorm", "A locked gate"],
                   correct: "A thunderstorm", segment: "s7", explanation: "go ahead in light rain 表示小雨照常。only be cancelled if there is a thunderstorm 与 called off 对应。",
                   misconception: "混淆照常进行与取消的条件")
        ]
    )

    private static func fill(
        _ id: String, _ prompt: String, _ instruction: String, _ answers: [String], words: Int,
        segment: String, explanation: String, misconception: String
    ) -> LearningQuestion {
        LearningQuestion(
            id: id, version: 1, ruleVersion: 1, prompt: prompt, instruction: instruction, options: [],
            rule: .text(accepted: answers, caseSensitive: false, maximumWords: words),
            explanation: explanation, segmentID: segment, misconception: misconception
        )
    }
}

private struct BuiltInListeningClip {
    let name: String
    let duration: TimeInterval
    let segments: [ListeningSegment]

    func material(title: String, subtitle: String, questions: [LearningQuestion]) -> ListeningMaterial {
        ListeningMaterial(id: name, version: 1, title: title, subtitle: subtitle, audioName: name,
                          duration: duration, segments: segments, questions: questions)
    }

    static let denialParcel = BuiltInListeningClip(name: "denial-parcel", duration: 6.536666667, segments: [
        .init(id: "s1", start: 0.000000000, end: 6.236666667, text: "Please don't put the parcel by the front door. Leave it with the receptionist, who can sign for it."),
    ])

    static let denialPool = BuiltInListeningClip(name: "denial-pool", duration: 5.437291667, segments: [
        .init(id: "s1", start: 0.000000000, end: 5.137291667, text: "The outdoor pool isn't open this morning. The swimming lesson is in the indoor pool."),
    ])

    static let timeGarden = BuiltInListeningClip(name: "time-garden", duration: 7.175333333, segments: [
        .init(id: "s1", start: 0.000000000, end: 6.875333333, text: "The café starts serving at a quarter past eight, but the guided garden tour starts at a quarter to nine."),
    ])

    static let timeFerry = BuiltInListeningClip(name: "time-ferry", duration: 6.311958333, segments: [
        .init(id: "s1", start: 0.000000000, end: 6.011958333, text: "This afternoon, check-in closes at twenty past two. The ferry itself leaves at half past two."),
    ])

    static let paraphraseCycle = BuiltInListeningClip(name: "paraphrase-cycle", duration: 4.966666667, segments: [
        .init(id: "s1", start: 0.000000000, end: 4.666666667, text: "Everyone on the cycling tour must reserve a place by Friday."),
    ])

    static let paraphraseWalk = BuiltInListeningClip(name: "paraphrase-walk", duration: 5.150000000, segments: [
        .init(id: "s1", start: 0.000000000, end: 4.850000000, text: "Your ticket covers the guided walk, so there is no additional charge for the tour."),
    ])

    static let pluralStudio = BuiltInListeningClip(name: "plural-studio", duration: 5.757291667, segments: [
        .init(id: "s1", start: 0.000000000, end: 5.457291667, text: "We'll need four brushes, one roll of paper, and a jar of water for each group."),
    ])

    static let pluralTorch = BuiltInListeningClip(name: "plural-torch", duration: 4.830000000, segments: [
        .init(id: "s1", start: 0.000000000, end: 4.530000000, text: "The guide will bring a torch. Please bring two batteries to check that it works."),
    ])

    static let mixedCommunity = BuiltInListeningClip(name: "mixed-community", duration: 24.095916667, segments: [
        .init(id: "s1", start: 0.000000000, end: 5.084666667, text: "We planned to hold the book sale on Thursday, but it has been moved to Saturday."),
        .init(id: "s2", start: 5.884666667, end: 10.178666667, text: "Don't leave your bag in the hallway. There are lockers next to the main entrance."),
        .init(id: "s3", start: 10.978666667, end: 14.344000000, text: "The story hour starts at twenty to eleven."),
        .init(id: "s4", start: 15.144000000, end: 18.915958333, text: "The workshop fee covers all the materials you use in class."),
        .init(id: "s5", start: 19.715958333, end: 23.295916667, text: "Put three rulers and one pencil on each table."),
    ])

    static let libraryTest = BuiltInListeningClip(name: "test-library", duration: 41.355791667, segments: [
        .init(id: "s1", start: 0.000000000, end: 5.115958333, text: "Good afternoon, Rivergate Library. You're through to the volunteering desk."),
        .init(id: "s2", start: 5.415958333, end: 9.628583333, text: "Hello. I'm free on weekdays. Are there any shifts early in the week?"),
        .init(id: "s3", start: 9.928583333, end: 17.817875000, text: "The Monday session is full, but there are places on Wednesday. We'll meet in the sorting room, just beyond the main desk."),
        .init(id: "s4", start: 18.117875000, end: 19.909833333, text: "What time should I get there?"),
        .init(id: "s5", start: 20.209833333, end: 27.139125000, text: "Volunteers should arrive at ten fifteen. Bring a photo ID. Pens and aprons will be provided."),
        .init(id: "s6", start: 27.439125000, end: 30.074458333, text: "Can I leave my bicycle in the courtyard?"),
        .init(id: "s7", start: 30.374458333, end: 35.757791667, text: "We used to allow that, but please use the rack beside the south entrance instead."),
        .init(id: "s8", start: 36.057791667, end: 41.055791667, text: "To reserve your place on the shift, send us an email before Friday."),
    ])

    static let wetlandTest = BuiltInListeningClip(name: "test-wetland", duration: 41.945250000, segments: [
        .init(id: "s1", start: 0.000000000, end: 4.764666667, text: "Welcome, everyone. Here's what you need to know for Saturday's wetland survey."),
        .init(id: "s2", start: 5.064666667, end: 12.538666667, text: "We had planned to meet at the main gate, but it will be locked for repairs. Please go to the greenhouse on the east side of the site."),
        .init(id: "s3", start: 12.838666667, end: 17.508000000, text: "At the service shed, use the code seven zero four two to open the door."),
        .init(id: "s4", start: 17.808000000, end: 22.806000000, text: "There will be drinking water at the top of the hill. The toilets are near the main entrance."),
        .init(id: "s5", start: 23.106000000, end: 29.042666667, text: "After the break, follow the gravel path. The paved path is reserved for delivery vehicles."),
        .init(id: "s6", start: 29.342666667, end: 35.909291667, text: "You can borrow a pair of binoculars for a five-pound deposit. Please return them by a quarter to five."),
        .init(id: "s7", start: 36.209291667, end: 41.645250000, text: "We'll go ahead in light rain. The survey will only be cancelled if there is a thunderstorm."),
    ])
}
