import Foundation

enum VocabularyCatalog {
    static let groups: [VocabularyGroup] = [
        group("study", "校园学习", [
            ("schedule", "schedule", "日程，时间安排", "I made a study schedule for the week.", "我为这一周制订了学习日程。"),
            ("revise", "revise", "复习功课", "I revise new words on the bus.", "我在公交车上复习新词。"),
            ("deadline", "meet a deadline", "赶上截止日期，按时交付", "We worked together to meet the deadline.", "我们合作按时完成了任务。"),
            ("feedback", "constructive feedback", "能帮助改进的反馈", "Her constructive feedback helped me revise my essay.", "她的建设性反馈帮助我修改了作文。")
        ]),
        group("campus", "校园与设施", [
            ("enrol", "enrol in", "报名参加课程", "You can enrol in the photography course online.", "你可以在线报名参加摄影课程。"),
            ("available", "available", "可获得的，可使用的", "A quiet room is available after four.", "四点以后有一间安静的房间可以使用。"),
            ("reserve", "reserve a seat", "预订座位", "Please reserve a seat before the talk.", "请在讲座前预订座位。"),
            ("equipment", "equipment", "设备，器材", "The workshop provides all the equipment.", "工作坊提供全部器材。")
        ]),
        group("travel", "出行与改口", [
            ("instead", "instead", "改为，作为替代", "Let's take the earlier train instead.", "我们改乘更早的那班火车吧。"),
            ("delay", "a delay", "延误", "There is a delay on the airport bus route.", "机场公交线路出现了延误。"),
            ("departure", "departure time", "出发时间", "Please check the departure time again.", "请再次核对出发时间。"),
            ("fare", "single fare", "单程票价", "The single fare is three pounds.", "单程票价是三英镑。")
        ]),
        group("environment", "环境与社区", [
            ("waste", "reduce waste", "减少浪费或废弃物", "Buying smaller amounts can reduce food waste.", "少量购买能减少食物浪费。"),
            ("residents", "local residents", "当地居民", "Local residents helped plan the new park.", "当地居民参与了新公园的规划。"),
            ("maintain", "maintain", "维护，使保持良好状态", "The council maintains the cycle paths.", "市议会负责维护自行车道。"),
            ("green-space", "green space", "绿地", "The city needs more public green space.", "这座城市需要更多公共绿地。")
        ]),
        group("arguments", "观点与论证", [
            ("factor", "a contributing factor", "造成某种结果的因素之一", "Cost is a contributing factor in that decision.", "费用是影响那项决定的因素之一。"),
            ("weigh", "weigh the benefits", "衡量好处", "We need to weigh the benefits against the cost.", "我们需要权衡利弊和成本。"),
            ("evidence", "supporting evidence", "支持某项观点的证据", "The writer gives supporting evidence for the claim.", "作者为这个主张提供了证据。"),
            ("feasible", "feasible", "可行的", "A smaller pilot is more feasible this year.", "今年做一个规模较小的试点更可行。")
        ]),
        pronunciationGroup
    ]

    private static func group(
        _ id: String, _ title: String, _ entries: [(String, String, String, String, String)]
    ) -> VocabularyGroup {
        VocabularyGroup(id: id, version: 2, title: title, entries: entries.map { value in
            VocabularyEntry(id: value.0, text: value.1, meaning: value.2, example: value.3, translation: value.4,
                            lexical: lexicalDetail(id: value.0, text: value.1, meaning: value.2, example: value.3, translation: value.4))
        })
    }
}
