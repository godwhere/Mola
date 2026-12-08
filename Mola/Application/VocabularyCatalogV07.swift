import Foundation

extension VocabularyCatalog {
    static let books: [VocabularyBook] = ImportedLearningCatalog.books.map {
        VocabularyBook(id: $0.id, title: $0.title, groupIDs: ImportedLearningCatalog.themes.map(\.id))
    } + [
        VocabularyBook(id: "ielts-foundation", title: "雅思基础 · 25 个示例用法", groupIDs: ["study", "campus", "travel", "environment", "arguments", "pronunciation"]),
        VocabularyBook(id: "campus-life", title: "校园与日常 · 共用已学进度", groupIDs: ["study", "campus", "travel", "pronunciation"])
    ]

    static let learningEntries: [VocabularyEntry] = {
        var seen = Set<String>()
        return (groups.flatMap(\.entries) + ImportedLearningCatalog.vocabulary).filter { seen.insert($0.id).inserted }
    }()

    private static let entriesByID = Dictionary(uniqueKeysWithValues: learningEntries.map { ($0.id, $0) })

    static func entry(id: String) -> VocabularyEntry? { entriesByID[id] }

    private static let alphabeticalEntries = learningEntries.sorted { lhs, rhs in
        let order = lhs.text.localizedStandardCompare(rhs.text)
        return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
    }

    private static let referenceEntriesByKind = Dictionary(grouping: alphabeticalEntries, by: \.referenceKind)

    private static let referenceBookMembership = Dictionary(uniqueKeysWithValues: books.map { book in
        var settings = VocabularySettings()
        settings.bookID = book.id
        return (book.id, Set(entries(settings: settings).map(\.id)))
    })

    static func referenceEntries(bookID: String?, matching query: String,
                                 kind: VocabularyReferenceKind? = nil,
                                 favoriteIDs: Set<String>? = nil) -> [VocabularyEntry] {
        let scope = bookID.flatMap { referenceBookMembership[$0] }
        let candidates = kind.map { referenceEntriesByKind[$0] ?? [] } ?? alphabeticalEntries
        let entries = scope == nil && favoriteIDs == nil ? candidates : candidates.filter {
            scope?.contains($0.id) != false && favoriteIDs?.contains($0.id) != false
        }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return entries }

        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        let dictionaryMatches = VocabularyDefinitionCatalog.chineseMatches(term)
        var exact: [VocabularyEntry] = []
        var prefixes: [VocabularyEntry] = []
        var dictionaryExact: [VocabularyEntry] = []
        var remaining: [VocabularyEntry] = []
        for entry in entries {
            let wordMatch = entry.text.range(of: term, options: options)
            if let range = wordMatch, range.lowerBound == entry.text.startIndex {
                if range.upperBound == entry.text.endIndex {
                    exact.append(entry)
                } else {
                    prefixes.append(entry)
                }
            } else if dictionaryMatches.direct.contains(entry.id) || entry.meaning == term {
                dictionaryExact.append(entry)
            } else if wordMatch != nil || entry.meaning.range(of: term, options: options) != nil
                        || dictionaryMatches.related.contains(entry.id) {
                remaining.append(entry)
            }
        }
        return exact + prefixes + dictionaryExact + remaining
    }

    static func entries(settings: VocabularySettings) -> [VocabularyEntry] {
        let book = books.first { $0.id == settings.bookID } ?? books[0]
        if let imported = ImportedLearningCatalog.books.first(where: { $0.id == book.id }) {
            var ids = Set(imported.entryIDs)
            if let themeID = settings.themeID {
                ids.formIntersection(ImportedLearningCatalog.themes.first { $0.id == themeID }?.entryIDs ?? [])
            }
            return ImportedLearningCatalog.vocabulary.filter { ids.contains($0.id) }
        }
        return groups.filter { book.groupIDs.contains($0.id) && (settings.themeID == nil || settings.themeID == $0.id) }.flatMap(\.entries)
    }

    static func themes(forBookID bookID: String) -> [ImportedVocabularyTheme] {
        if let book = ImportedLearningCatalog.books.first(where: { $0.id == bookID }) {
            let ids = Set(book.entryIDs)
            return ImportedLearningCatalog.themes.compactMap { theme in
                let matching = theme.entryIDs.filter { ids.contains($0) }
                return matching.isEmpty ? nil : ImportedVocabularyTheme(id: theme.id, title: theme.title, entryIDs: matching)
            }
        }
        guard let book = books.first(where: { $0.id == bookID }) else { return [] }
        return groups.filter { book.groupIDs.contains($0.id) }.map {
            ImportedVocabularyTheme(id: $0.id, title: $0.title, entryIDs: $0.entries.map(\.id))
        }
    }

    static func relatedEntries(to entry: VocabularyEntry) -> [VocabularyEntry] {
        guard let lemma = entry.lexical?.lemmaID else { return [] }
        return learningEntries.filter { $0.lexical?.lemmaID == lemma && $0.id != entry.id }
    }

    static let pronunciationGroup = VocabularyGroup(id: "pronunciation", version: 2, title: "同形词与不同读音", entries: [
        newEntry("record-verb", "record", "记录；录制", "We record each interview in a quiet room.", "我们在安静的房间里录制每次访谈。"),
        newEntry("record-noun", "record", "记录；记载", "Keep a record of the books you borrow.", "把你借阅的书记录下来。"),
        newEntry("read", "read", "阅读；读懂文字", "I read a short article every evening.", "我每天晚上读一篇短文。"),
        newEntry("lead-guide", "lead", "带领；引导", "Volunteers lead small groups around the museum.", "志愿者带领小组参观博物馆。"),
        newEntry("lead-metal", "lead", "铅，一种金属", "The old pipe contains lead.", "这根旧水管含铅。")
    ])

    private static func newEntry(_ id: String, _ text: String, _ meaning: String, _ example: String, _ translation: String) -> VocabularyEntry {
        VocabularyEntry(id: id, text: text, meaning: meaning, example: example, translation: translation,
                        lexical: lexicalDetail(id: id, text: text, meaning: meaning, example: example, translation: translation))
    }

    private struct Seed {
        let part: String
        let uk: String
        let us: String
        let context: String
        let wrong: [String]
        let reason: String
    }

    private static let seeds: [String: Seed] = [
        "schedule": Seed(part: "名词", uk: "ˈʃedʒ.uːl", us: "ˈskedʒ.uːl", context: "The tutor checked my schedule before choosing a meeting time.", wrong: ["考试成绩", "课程费用"], reason: "选择见面时间前查看的是时间安排。"),
        "revise": Seed(part: "动词", uk: "rɪˈvaɪz", us: "rɪˈvaɪz", context: "Maya will revise her notes before the exam.", wrong: ["忘记功课", "取消考试"], reason: "考前温习笔记，这里 revise 表示复习。"),
        "deadline": Seed(part: "动词搭配", uk: "miːt ə ˈded.laɪn", us: "miːt ə ˈded.laɪn", context: "The report is due Friday, so I must meet the deadline.", wrong: ["推迟交付日期", "增加报告篇幅"], reason: "周五到期，因此要在截止日期前完成。"),
        "feedback": Seed(part: "名词搭配", uk: "kənˈstrʌk.tɪv ˈfiːd.bæk", us: "kənˈstrʌk.tɪv ˈfiːd.bæk", context: "The teacher's constructive feedback explained how to make my argument clearer.", wrong: ["没有理由的批评", "考试的原始分数"], reason: "指出怎样改进论证，因此是有助改进的反馈。"),
        "enrol": Seed(part: "动词搭配", uk: "ɪnˈrəʊl ɪn", us: "ɪnˈroʊl ɪn", context: "I want to enrol in an evening English class.", wrong: ["退出一门课", "为课程付退款"], reason: "想参加晚间英语课，enrol in 表示报名。"),
        "available": Seed(part: "形容词", uk: "əˈveɪ.lə.bəl", us: "əˈveɪ.lə.bəl", context: "Only two computers are available in the library today.", wrong: ["已经损坏的", "特别昂贵的"], reason: "句子说今天只有两台电脑可供使用。"),
        "reserve": Seed(part: "动词搭配", uk: "rɪˈzɜːv ə siːt", us: "rɪˈzɝːv ə siːt", context: "You should reserve a seat because the lecture is popular.", wrong: ["取消讲座", "更换座椅"], reason: "讲座受欢迎，建议提前预订座位。"),
        "equipment": Seed(part: "不可数名词", uk: "ɪˈkwɪp.mənt", us: "ɪˈkwɪp.mənt", context: "Students must return the camera equipment after the project.", wrong: ["摄影经验", "项目预算"], reason: "相机相关器材需要归还，equipment 表示设备且通常不可数。"),
        "instead": Seed(part: "副词", uk: "ɪnˈsted", us: "ɪnˈsted", context: "The café is closed; let's go to the library instead.", wrong: ["与此同时", "从来不"], reason: "咖啡馆关门，改去图书馆，表示替代选择。"),
        "delay": Seed(part: "名词", uk: "ə dɪˈleɪ", us: "ə dɪˈleɪ", context: "Heavy rain caused a delay of twenty minutes.", wrong: ["提前出发", "票价折扣"], reason: "大雨使行程晚了二十分钟，属于延误。"),
        "departure": Seed(part: "名词搭配", uk: "dɪˈpɑː.tʃə taɪm", us: "dɪˈpɑːr.tʃɚ taɪm", context: "The screen shows a new departure time for our flight.", wrong: ["到达机场的地址", "行李领取地点"], reason: "屏幕更新的是航班何时出发。"),
        "fare": Seed(part: "名词搭配", uk: "ˈsɪŋ.ɡəl feə", us: "ˈsɪŋ.ɡəl fer", context: "A return ticket costs less than two single fares.", wrong: ["往返票价", "行李超重费用"], reason: "往返票与两次单程票的费用作比较。"),
        "waste": Seed(part: "动词搭配", uk: "rɪˈdjuːs weɪst", us: "rɪˈduːs weɪst", context: "Reusable cups help the college reduce waste.", wrong: ["加快购买速度", "增加垃圾数量"], reason: "重复使用杯子可以减少废弃物。"),
        "residents": Seed(part: "复数名词搭配", uk: "ˈləʊ.kəl ˈrez.ɪ.dənts", us: "ˈloʊ.kəl ˈrez.ə.dənts", context: "Local residents asked for a safer crossing near their homes.", wrong: ["短暂停留的游客", "远方的供应商"], reason: "在住所附近提出需求的人是当地居民。"),
        "maintain": Seed(part: "动词", uk: "meɪnˈteɪn", us: "meɪnˈteɪn", context: "A small team will maintain the public gardens.", wrong: ["拆除", "出售"], reason: "团队照料公共花园，使其保持良好状态。"),
        "green-space": Seed(part: "名词搭配", uk: "ɡriːn speɪs", us: "ɡriːn speɪs", context: "The new housing plan includes green space for children to play.", wrong: ["地下停车场", "室内办公区"], reason: "住宅计划给儿童保留了室外绿地。"),
        "factor": Seed(part: "名词搭配", uk: "ə kənˈtrɪb.juː.tɪŋ ˈfæk.tə", us: "ə kənˈtrɪb.juː.tɪŋ ˈfæk.tɚ", context: "Poor lighting was a contributing factor in the accident.", wrong: ["唯一确定的结果", "与事件无关的消息"], reason: "照明不足促成了事故，但不意味着它是唯一原因。"),
        "weigh": Seed(part: "动词搭配", uk: "weɪ ðə ˈben.ɪ.fɪts", us: "weɪ ðə ˈben.ə.fɪts", context: "Before changing jobs, I need to weigh the benefits carefully.", wrong: ["称量物品的重量", "忽略所有优点"], reason: "换工作前要衡量好处，这里的 weigh 是抽象用法。"),
        "evidence": Seed(part: "不可数名词搭配", uk: "səˈpɔː.tɪŋ ˈev.ɪ.dəns", us: "səˈpɔːr.tɪŋ ˈev.ə.dəns", context: "The survey provides supporting evidence for the proposed change.", wrong: ["未经核实的猜测", "完全相反的结论"], reason: "调查为改变方案提供了支持观点的依据。"),
        "feasible": Seed(part: "形容词", uk: "ˈfiː.zə.bəl", us: "ˈfiː.zə.bəl", context: "With our limited budget, a smaller event is more feasible.", wrong: ["不切实际的", "已经结束的"], reason: "预算有限，小型活动更容易实际办成。"),
        "record-verb": Seed(part: "动词", uk: "rɪˈkɔːd", us: "rɪˈkɔːrd", context: "Please record your answer so that you can listen to it later.", wrong: ["一份书面记载", "提前结束作答"], reason: "请把答案录下来；record 在这里是动词，重音在后。"),
        "record-noun": Seed(part: "名词", uk: "ˈrek.ɔːd", us: "ˈrek.ɚd", context: "The clinic keeps a record of each visit.", wrong: ["正在录制", "预约一位医生"], reason: "a record 是一次就诊的记录；名词重音在前。"),
        "read": Seed(part: "动词", uk: "riːd", us: "riːd", context: "Yesterday I read an article about city parks.", wrong: ["撰写一篇文章", "丢失一本书"], reason: "这里仍是阅读，但 Yesterday 提示过去时，read 读 /red/。"),
        "lead-guide": Seed(part: "动词", uk: "liːd", us: "liːd", context: "Our guide will lead us through the forest.", wrong: ["一种金属", "落在队伍后面"], reason: "导游带领大家穿过森林，读 /liːd/。"),
        "lead-metal": Seed(part: "不可数名词", uk: "led", us: "led", context: "The laboratory found lead in a sample of old paint.", wrong: ["带领一支队伍", "比赛中的领先位置"], reason: "旧油漆样本中检出的是金属铅，读 /led/。")
    ]

    static func lexicalDetail(id: String, text: String, meaning: String, example: String, translation: String) -> VocabularyLexicalDetail? {
        guard let seed = seeds[id] else { return nil }
        let special = ["record-verb", "record-noun", "read", "lead-guide", "lead-metal"].contains(id)
        let lemma = id.hasPrefix("record-") ? "record" : id.hasPrefix("lead-") ? "lead" : id
        var usages = [VocabularyUsage(id: "default", label: id == "read" ? "原形 / 一般现在时" : seed.part, example: example, translation: translation, spokenTerm: text)]
        var pronunciations = [
            VocabularyPronunciation(id: "\(id).uk.default", accent: .british, ipa: seed.uk, usageIDs: ["default"], source: special ? "Cambridge 公开词条核对 · 音标 v1" : "Mola 教学音标 v1"),
            VocabularyPronunciation(id: "\(id).us.default", accent: .american, ipa: seed.us, usageIDs: ["default"], source: special ? "Cambridge 公开词条核对 · 音标 v1" : "Mola 教学音标 v1")
        ]
        if id == "read" {
            usages.append(VocabularyUsage(id: "past", label: "过去式 / 过去分词", example: "I read the whole article yesterday.", translation: "我昨天读完了整篇文章。", spokenTerm: "read"))
            for accent in VocabularyAccent.allCases {
                pronunciations.append(VocabularyPronunciation(id: "read.\(accent.rawValue).past", accent: accent, ipa: "red", usageIDs: ["past"], source: "Cambridge 公开词条核对 · 音标 v1"))
            }
        }
        let choices = [VocabularyChoice(id: "correct", text: meaning)] + seed.wrong.enumerated().map { VocabularyChoice(id: "distractor-\($0.offset)", text: $0.element) }
        let offset = id.utf8.reduce(0) { $0 + Int($1) } % choices.count
        let rotated = Array(choices.dropFirst(offset)) + Array(choices.prefix(offset))
        return VocabularyLexicalDetail(version: 1, lemmaID: lemma, partOfSpeech: seed.part,
                                       note: id == "enrol" ? "美式常拼作 enroll in。" : id == "read" ? "时态改变读音，词义与记忆进度共用。" : nil,
                                       usages: usages, pronunciations: pronunciations,
                                       exercise: VocabularyExercise(usageID: id == "read" ? "past" : "default", prompt: seed.context + "\n这里的 \(text) 表示什么？", choices: rotated, answerID: "correct", explanation: seed.reason),
                                       requiresContextAudio: special, contentSource: "雅思魔啦自编例句、译文和练习 · v1")
    }
}
