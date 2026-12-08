import Foundation

enum ReadingCatalog {
    static let tests = [library, roofPlots, quietMaps, rainGardens, bikes, archive, glass, shade] + ImportedLearningCatalog.reading

    private static let library = test("library-evenings", "Longer Library Hours", "公共服务 · 开放时间与试行安排",
                                      difficulty: .foundation, minutes: 4, paragraphs: [
        """
        The Elm Street Library currently closes at eight on weekdays. From next month, it will stay open until ten on Tuesdays and Thursdays. The library chose those evenings after an adult education centre nearby moved two of its classes to an earlier time. Learners can now visit the library on their way home. Weekend opening hours will remain unchanged.
        """,
        """
        During the trial, the main reading room and the self-service machines will stay open until the building closes. The staffed counter will close at nine, so visitors who need a new library card must arrive earlier. Visitors can continue to borrow books from the machines during the final hour.
        """,
        """
        The change is a twelve-week trial. The library will count visits after nine and ask people why they came. The results will help the library decide whether to retain the late evenings. Its director says that a busy opening week alone will not be enough to make the change permanent.
        """
    ], questions: [
        judge("The library will open earlier on Saturdays.", .falseFact, 1, "Weekend opening hours will remain unchanged.",
              "周末开放时间维持原样，和周六提前开门相矛盾。", "Saturdays 属于 weekend", "把工作日试行的调整套到周末"),
        choose("Why did the library choose Tuesdays and Thursdays?", ["Its machines run faster on those days.", "A nearby centre changed the time of its classes.", "Its weekend visitors wanted a new counter."],
               1, 1, "an adult education centre nearby moved two of its classes to an earlier time",
               "图书馆因附近成人教育中心的课程安排变动而选择这两个晚上。", "changed the time ↔ moved ... to an earlier time", "将其他段谈及的设备误作原因"),
        fill("After nine, visitors can still borrow books using the ____.", ["self-service machines"], 2, 2,
             "The main reading room and the self-service machines", "九点后人工柜台关闭，仍可通过自助设备借书。", "借书渠道：machines；self-service 是连字符词", "把仍开放的阅览室误作借书设备"),
        judge("The trial will collect information about why people visited.", .trueFact, 3, "ask people why they came",
              "是否了解来访原因，原文直接说明会询问。", "why they came ↔ why people visited", "忽略 and 后的第二项调查内容"),
        judge("Most visitors after nine are students.", .notGiven, 3, "The library will count visits after nine",
              "文章说明要统计夜间人数，还未给出学生占比。", "count visits 只说明统计行为", "从教育中心的例子推断大多数访客身份")
    ])

    private static let roofPlots = test("roof-planting", "Growing on the Roof", "城市种植 · 小型对照试验",
                                        difficulty: .foundation, minutes: 5, paragraphs: [
        """
        A learning centre built six small planting beds on its flat roof. All six received the same number of young lettuce plants and the same amount of soil. In three beds, students covered the soil with a thin layer of bark. The other three beds were left uncovered. The group wanted to learn whether covering the soil would change how often plants needed watering.
        """,
        """
        Every morning before class, the students checked moisture at the same depth in each bed. They watered a bed only when its soil fell below an agreed level. The uncovered beds needed water on more days during the first warm fortnight. The two groups needed water on almost the same number of days after the weather cooled.
        """,
        """
        The students did not sell any of the lettuce. Their teacher plans to repeat the trial with beans, which have deeper roots, before applying the result to other crops. A separate volunteer team has offered to help check how the bark changes over a full year.
        """
    ], questions: [
        judge("The students wanted to find out whether a surface covering would affect watering frequency.", .trueFact,
              1, "whether covering the soil would change how often plants needed watering",
              "两组的差异是表面有无覆盖，关注指标是浇水频率。", "watering frequency ↔ how often ... needed watering", "把后续豆类试验当作本次对照对象"),
        fill("The students used a layer of ____ as the covering.", ["bark"], 1, 1, "a thin layer of bark",
             "三块种植床上覆盖的是树皮。", "covering ↔ covered the soil", "把被覆盖的土壤写成覆盖材料"),
        judge("In the warm fortnight, uncovered beds needed water on more days.", .trueFact, 2,
              "The uncovered beds needed water on more days during the first warm fortnight.",
              "比较对象、时间段和频率都与原文相符。", "warm fortnight ↔ first warm fortnight", "将转凉后的结果混入比较"),
        judge("The beans for the next trial have already been planted.", .notGiven, 3, "plans to repeat the trial with beans",
              "有重复试验的计划，但文中没有交代是否已开始种豆。", "plans to repeat 没有交代播种日期", "把计划自动当成已发生或明确未发生")
    ])

    private static let quietMaps = test("quiet-maps", "Mapping a Quieter Route", "城市声音 · 测量和居民体验",
                                        difficulty: .intermediate, minutes: 6, paragraphs: [
        """
        Residents of Brook Lane marked streets they described as pleasant on a town map. The council compared these marks with readings taken from a portable sound meter. A researcher carried the meter along each route twice at midday. A fixed protocol meant that all routes were walked at approximately the same speed.
        """,
        """
        Surprisingly, a riverside path received the most positive comments even though its average sound level was similar to that of a street beside the bus station. In diaries, walkers described the riverside sounds as varied but predictable: water and birds could be heard even when a brief gust was louder. By contrast, several people reported that engines starting suddenly beside the station made them uneasy.
        """,
        """
        The diaries therefore helped the council interpret the recordings, but the researchers did not infer that any single sound caused people to choose a route. The two places also differed in shade and in the number of seats. The council will add evening measurements before proposing a walking route for commuters.
        """
    ], questions: [
        choose("What did the fixed protocol help the researcher keep similar across routes?", ["The number of available seats", "The walking speed", "The kinds of sounds recorded"],
               1, 1, "all routes were walked at approximately the same speed",
               "统一的流程让各路线的步速近似。", "keep similar ↔ approximately the same", "把环境特征误作受控变量"),
        judge("The riverside path had a clearly lower average sound level than the station street.", .falseFact, 2,
              "its average sound level was similar to that of a street beside the bus station",
              "测得的平均音量接近，并没有更低的明确差异。", "similar 与 clearly lower 矛盾", "用更高的好感度替代音量测量"),
        choose("What helped researchers make sense of the sound readings?", ["The model of the meter", "Walkers' diaries", "Evening recordings"],
               1, 3, "The diaries therefore helped the council interpret the recordings",
               "游人日记提供了体验背景，辅助理解测量记录。", "make sense of ↔ interpret", "将主要测量工具或尚未进行的测量当作解释材料"),
        choose("Why were the researchers cautious about assigning a cause to people's choices?", ["The locations differed in other qualities.", "The meter had stopped working by midday.", "The routes were never compared."],
               0, 3, "The two places also differed in shade and in the number of seats.",
               "遮阴和座椅数量等差异也可能影响路线选择。", "other qualities ↔ shade and ... seats", "把合理的解释当成已经证明的原因"),
        judge("The planned evening measurements will be performed by the same researcher.", .notGiven, 3,
              "The council will add evening measurements",
              "文章明确有晚间测量计划，却没有指定执行者。", "机构承担计划，执行人员未写", "将开头的执行者默认延伸到新阶段")
    ])

    private static let rainGardens = test("rain-gardens", "A Garden for the First Rain", "雨水管理 · 径流、对照与安全旁通",
                                          difficulty: .intermediate, minutes: 7, paragraphs: [
        """
        A school replaced part of a paved courtyard with a rain garden. Water from the roof now flows into a shallow planted basin. The designers hoped to delay the flow of water during a storm so that less of it would reach the street drain at once. The aim was to reduce the peak flow, not to store all the rain that fell on the site.
        """,
        """
        For six weeks, pupils compared the water passing into the street drain with water from a similar roof that drained directly onto pavement. They recorded the first flush, the initial flow that often carries the most dust from a roof. In most storms the flush from the garden side arrived later. The study did not measure the concentration of dust in the water.
        """,
        """
        A narrow channel at one corner allows excess water to bypass the basin during very heavy rain. This protects the footpath from water that would otherwise collect at the entrance. The school will survey the plants after the winter, since the short monitoring period did not show how well species would survive a long cold spell.
        """
    ], questions: [
        choose("What did the designers primarily want the garden to do?", ["Delay the arrival of some water at the drain", "Store every drop falling on the site", "Reduce the amount of rain falling on the roof"],
               0, 1, "reduce the peak flow, not to store all the rain",
               "目标是削减同时流到街道排水口的高峰流量，通过延缓屋面径流实现。", "delay the flow ↔ reduce the peak flow", "将部分缓冲误读为完全储存"),
        fill("The initial flow coming off the roof is called the ____.", ["first flush"], 2, 2,
             "the first flush, the initial flow", "逗号后的内容对 first flush 作了直接定义。", "initial flow ↔ first flush", "选取句中的 dust 等邻近词"),
        choose("Which measurement was outside the pupils' study?", ["When initial runoff arrived", "A comparison between two roofs", "The concentration of dust in runoff"],
               2, 2, "The study did not measure the concentration of dust in the water.",
               "文中说明记录了初期径流的时间，但没有测量尘土浓度。", "outside the study ↔ did not measure", "把背景常识当作实际测量结果"),
        choose("What is the purpose of the narrow channel?", ["To water the basin plants each night", "To divert excess water away from the basin", "To sample dust before the water reaches the garden"],
               1, 3, "allows excess water to bypass the basin",
               "极大降雨时，旁通渠把溢出的水绕开种植区，保护人行部位。", "divert ... away ↔ bypass", "将测量活动和设施用途混淆"),
        fill("The school plans a plant survey after the ____.", ["winter"], 1, 3,
             "The school will survey the plants after the winter", "植物调查安排在冬季结束后。",
             "plans a plant survey ↔ will survey the plants", "把 Cold spell 当成具体安排")
    ])

    private static let bikes = test("bike-docks", "Bicycles After Dark", "共享单车 · 库存、运营与证据范围",
                                    difficulty: .intermediate, minutes: 6, paragraphs: [
        """
        In the early months of a bicycle-share scheme, planners expected empty docks to be a problem mainly around the railway station. In fact, many late journeys ended at the riverside housing blocks rather than downtown. By seven the following morning, the housing docks were often full and some returning riders had to try a different block.
        """,
        """
        Instead of adding new docks immediately, the operator moved a small number of bicycles from the housing area to two neighbourhood shops before the morning peak. The shops were already licensed as collection points. The operator measured the number of riders turned away at each housing dock, rather than simply counting the bicycles it moved.
        """,
        """
        Over the first month, most housing docks recorded fewer unsuccessful returns, but a dock beside a footbridge showed no change. Interviews suggested that temporary repairs had diverted cyclists towards it. The researchers left that dock in their report because it showed how a street closure could affect the apparent success of an operational change.
        """
    ], questions: [
        choose("Which finding differed from the planners' initial expectation?", ["Many late rides ended near housing blocks.", "Fewer people used bicycles after sunrise.", "Most of the docks had opened beside the railway."],
               0, 1, "many late journeys ended at the riverside housing blocks rather than downtown",
               "原先关注车站周围，但夜间车辆实际集中回到居民区。", "late rides ended ↔ late journeys ended", "只读预期，忽略 In fact 引出的观察"),
        fill("The operator took some bicycles to two neighbourhood ____.", ["shops"], 1, 2,
             "to two neighbourhood shops before the morning peak", "搬走的车辆去向是两个社区商店。", "took ... to ↔ moved ... to", "把出发地 housing area 当作去向"),
        judge("The operator judged the change solely by the number of bicycles it moved.", .falseFact, 2,
              "measured the number of riders turned away at each housing dock",
              "考察的是退车失利的人数，而非单纯搬车量。", "rather than simply 标出不同的评价指标", "只看到文章同时提及的搬车数量"),
        judge("Temporary work near the footbridge was suggested as a reason for an unusual result.", .trueFact, 3,
              "Interviews suggested that temporary repairs had diverted cyclists towards it.",
              "临时维修改变了线路选择，可能解释那一处未改善。", "temporary work ↔ temporary repairs", "把可能原因误读为完全确定的因果律"),
        judge("The cost to hire a bicycle stayed the same that month.", .notGiven, 3,
              "Over the first month, most housing docks recorded fewer unsuccessful returns",
              "整月结果描述退车失利次数，没有说明租用价格变化。", "返回次数与租用价格是不同指标", "把运营调整推成价格调整")
    ])

    private static let archive = test("archive-paper", "Keeping the Pages Intact", "纸质档案 · 环境稳定性与实验限制",
                                      difficulty: .advanced, minutes: 8, paragraphs: [
        """
        In moving a collection of local maps, a regional archive had to choose between two rooms. One was cooler overall but its humidity rose each time a delivery door opened. A second room was slightly warmer, with a steadier humidity. The archivists chose the second room because the maps repeatedly expanded and contracted when exposed to humidity changes, putting strain on fragile folds.
        """,
        """
        To evaluate the choice, technicians placed small sheets of comparable paper in both rooms. They filmed the sheets against a fine grid so that changes in width could be measured without touching the paper. After a year, the sheets in the warmer room had moved less. The study was concerned with physical movement; the researchers did not investigate whether ink faded.
        """,
        """
        The sample sheets were made from the same kind of fibre as many, but not all, of the maps. In particular, the trial did not include the very thin papers used for several railway plans. The archive will inspect those plans separately. The archivists say the comparison guided a useful local decision, but they hesitate to recommend a single room setting for every collection.
        """
    ], questions: [
        choose("Why was the second room selected despite being warmer?", ["It had more space for staff.", "Its humidity was more stable.", "Its door was used less often than before."],
               1, 1, "slightly warmer, with a steadier humidity",
               "纸张随湿度反复变化会伸缩。档案员选择湿度更平稳的房间。", "more stable ↔ steadier", "看到 cooler 就认为对所有纸张一定更好"),
        fill("To measure widths without touching the samples, the technicians filmed them against a ____.", ["fine grid", "grid"], 2, 2,
             "filmed the sheets against a fine grid", "网格提供比对基准，避免接触样品纸。", "measure ... without touching ↔ film against a grid", "写成测量结果 width 而不是参照物"),
        judge("The researchers examined whether the ink had lost colour.", .falseFact, 2,
              "the researchers did not investigate whether ink faded",
              "研究没有考察褪色，只测了纸张的物理变化。", "lost colour ↔ faded", "把常见的纸品保护问题当作试验指标"),
        choose("What leads the archive to inspect certain railway plans separately?", ["Their thin paper was outside the trial sample.", "Their ink faded more slowly than expected.", "Their dates could not be read."],
               0, 3, "the trial did not include the very thin papers used for several railway plans",
               "试验样品没有覆盖这批铁路图纸的纸张材质。", "outside the trial sample ↔ did not include", "把另行检查误作已经发现损坏"),
        judge("The delivery door will be replaced during the next year.", .notGiven, 1,
              "its humidity rose each time a delivery door opened",
              "门是湿度变化的相关因素，文章没有提出更换计划。", "观察到影响不等于计划更换", "把技术上可想象的措施当成事实"),
        judge("The archivists recommended one setting for every collection.", .falseFact, 3,
              "they hesitate to recommend a single room setting for every collection",
              "他们强调本地决策的适用性，并未作普遍建议。", "hesitate to recommend 与已推荐不同", "把局部结果泛化为所有集合")
    ])

    private static let glass = test("harbour-glass", "Reading a Harbour's Broken Glass", "考古方法 · 不同线索及其限度",
                                    difficulty: .advanced, minutes: 9, paragraphs: [
        """
        Excavators working beside a former harbour found broken glass in the foundations of a warehouse. Some fragments had flat edges like window panes, whereas others curved in the same way as small bottles. At first the team tried to assign the fragments to rooms in the building, but the glass had been mixed into construction fill brought from elsewhere. Its final position could therefore say little about where an object was originally used.
        """,
        """
        The team turned instead to marks on the fragments. A layer of dull abrasion on several curved pieces suggested that they had been moved around before burial. On other pieces, fresh-looking edges were consistent with breakage during building work. These patterns were suggestive, but a mark could have more than one cause; abrasion alone did not prove that any particular fragment reached the site by water.
        """,
        """
        Separate evidence came from a handwritten account listing loads of discarded materials brought to the harbour. The account supported the general idea that builders reused local waste. It did not name the warehouse, so linking it to the excavation remained uncertain. Researchers published the physical observations and the documentary comparison separately to make the limits of the interpretation clear.
        """
    ], questions: [
        choose("Why was the original use of the glass difficult to infer from its position?", ["The warehouse walls had been moved intact.", "The foundation fill came from another place.", "All objects had exactly the same shape."],
               1, 1, "the glass had been mixed into construction fill brought from elsewhere",
               "玻璃随外来的回填材料混入地基，发现位置不能指示原使用地点。", "came from another place ↔ brought from elsewhere", "把出土地点等同于物品使用地点"),
        fill("The surface wear on several curved pieces is described as dull ____.", ["abrasion"], 1, 2,
             "A layer of dull abrasion", "题目已经给了 dull，空格填表面磨蚀 abrasion。", "surface wear ↔ abrasion", "抄写连带形容词，超过一词限制"),
        judge("Abrasion proved that every marked fragment had arrived by water.", .falseFact, 2,
              "abrasion alone did not prove that any particular fragment reached the site by water",
              "单靠磨蚀证明不了运输路线，绝对断言与原文相反。", "proved 对应 did not prove", "把可解释的现象当成足够的证据"),
        choose("How did the handwritten account help interpret the findings?", ["It showed exactly which room contained the bottles.", "It offered general evidence for reuse of waste.", "It traced each marked fragment to a named boat."],
               1, 3, "supported the general idea that builders reused local waste",
               "文献支持回用废料的总体解释，但无法把它钉在这座仓库。", "general evidence ↔ general idea", "把广义支持误读为精确对应"),
        judge("The writer of the handwritten account witnessed every load arriving.", .notGiven, 3,
              "a handwritten account listing loads of discarded materials",
              "文中说明账目记录的对象，但没有交代作者如何获得每条信息。", "listing loads 与亲眼见证是两种不同主张", "从有详细账目推定目击者身份"),
        judge("The team reported observations and the documentary comparison separately.", .trueFact, 3,
              "published the physical observations and the documentary comparison separately",
              "他们分开报告两种证据，读者可追踪推断边界。", "reported ↔ published", "忽略句尾 separately")
    ])

    private static let shade = test("school-shade", "Shade Beyond the Temperature Reading", "校园热环境 · 指标选择与推广限制",
                                    difficulty: .advanced, minutes: 8, paragraphs: [
        """
        A secondary school considered two ways to make its yard more comfortable at lunch: replacing the dark paving with pale bricks and putting a thin canopy over part of the yard. To compare the sites, volunteers used two identical thermometers at the same height. They also measured the surface beneath each instrument. The volunteers were asked to keep clear of nearby windows because reflected sunlight could distort a local reading.
        """,
        """
        The pale bricks were cooler to touch than the old paving. Air temperatures recorded at head height, however, were almost identical above the two surfaces. The canopy changed the air reading very little as well. Nevertheless, more pupils described the canopy area as comfortable. The investigators suggested that cutting direct sunlight on the body might explain this difference.
        """,
        """
        The trial ran for three warm weeks at one school. It did not compare how the alternatives behaved after rain, and the researchers avoided recommending a universal design. The school will keep both test areas throughout the next summer and collect reports at different times of day.
        """
    ], questions: [
        choose("Why were the volunteers asked to avoid the windows?", ["The instrument height was hard to check there.", "Reflected light could affect their measurements.", "Pupils needed those spaces to queue for lunch."],
               1, 1, "reflected sunlight could distort a local reading",
               "避免窗边反射光造成局部测量偏差。", "affect the measurements ↔ distort a local reading", "将参与者动线误作测量限制"),
        judge("Air above the pale bricks was much cooler than air above the old paving.", .falseFact, 2,
              "were almost identical above the two surfaces",
              "砖面触感变凉，头部高度的空气读数却几乎一样。", "air temperature 与 surface temperature 是不同指标", "偷换测量对象"),
        fill("The investigators thought the canopy might improve comfort by reducing ____ on the body.", ["direct sunlight"], 2, 2,
             "cutting direct sunlight on the body", "遮阳棚可能通过减少身体直晒来提升舒适度。", "reducing ↔ cutting", "将变化很小的空气温度当作解释"),
        judge("The researchers assessed the alternatives in wet conditions.", .falseFact, 3,
              "It did not compare how the alternatives behaved after rain",
              "研究明确没有做雨后对比。", "wet conditions ↔ after rain", "把还没测的条件当成证据"),
        judge("The next summer's reports will use a mobile app.", .notGiven, 3,
              "collect reports at different times of day",
              "有记录计划且将覆盖不同时段，但没有说明使用何种工具。", "reports 只说明数据形式", "用常见工具填补未说明的信息")
    ])

    private struct QuestionDraft {
        let kind: ReadingQuestionKind
        let prompt: String
        let options: [LearningQuestion.Option]
        let rule: LearningAnswerRule
        let instruction: String?
        let paragraph: Int
        let quote: String
        let explanation: String
        let paraphrase: String
        let misconception: String
    }

    private static func test(
        _ id: String, _ title: String, _ summary: String,
        difficulty: ReadingDifficulty, minutes: Int, paragraphs: [String], questions: [QuestionDraft]
    ) -> ReadingTestSet {
        let source = paragraphs.enumerated().map { index, text in
            ReadingParagraph(id: "\(id)-p\(index + 1)", text: text)
        }
        let items = questions.enumerated().map { index, draft in
            let paragraph = source[draft.paragraph - 1]
            let quote = ReadingTextSpan.locate(draft.quote, in: paragraph).first
                ?? ReadingTextSpan(paragraphID: paragraph.id, startUTF16: 0, endUTF16: 0, excerpt: draft.quote)
            let item = LearningQuestion(
                id: "\(id)-q\(index + 1)", version: 1, ruleVersion: 1, prompt: draft.prompt,
                instruction: draft.instruction, options: draft.options, rule: draft.rule,
                explanation: draft.explanation, segmentID: nil, misconception: draft.misconception
            )
            return ReadingQuestion(kind: draft.kind, item: item, evidence: quote, paraphrase: draft.paraphrase)
        }
        return ReadingTestSet(id: id, version: 1, title: title, summary: summary, difficulty: difficulty,
                              limitSeconds: minutes * 60, paragraphs: source, questions: items)
    }

    private static func choose(
        _ prompt: String, _ options: [String], _ correct: Int, _ paragraph: Int, _ quote: String,
        _ explanation: String, _ paraphrase: String, _ misconception: String
    ) -> QuestionDraft {
        let choices = options.enumerated().map { index, text in
            LearningQuestion.Option(id: "choice-\(index + 1)", text: text)
        }
        return QuestionDraft(kind: .singleChoice, prompt: prompt, options: choices,
                             rule: .choice(correctID: "choice-\(correct + 1)"), instruction: nil,
                             paragraph: paragraph, quote: quote, explanation: explanation,
                             paraphrase: paraphrase, misconception: misconception)
    }

    private static func fill(
        _ prompt: String, _ accepted: [String], _ limit: Int, _ paragraph: Int, _ quote: String,
        _ explanation: String, _ paraphrase: String, _ misconception: String
    ) -> QuestionDraft {
        QuestionDraft(kind: .shortAnswer, prompt: prompt, options: [],
                      rule: .text(accepted: accepted, caseSensitive: false, maximumWords: limit),
                      instruction: "用原文作答，最多 \(limit) 个英文单词。",
                      paragraph: paragraph, quote: quote, explanation: explanation,
                      paraphrase: paraphrase, misconception: misconception)
    }

    private static func judge(
        _ prompt: String, _ correct: ReadingJudgment, _ paragraph: Int, _ quote: String,
        _ explanation: String, _ paraphrase: String, _ misconception: String
    ) -> QuestionDraft {
        QuestionDraft(kind: .trueFalseNotGiven, prompt: prompt, options: ReadingJudgment.options,
                      rule: .choice(correctID: correct.rawValue), instruction: "根据原文判断陈述。",
                      paragraph: paragraph, quote: quote, explanation: explanation,
                      paraphrase: paraphrase, misconception: misconception)
    }
}
