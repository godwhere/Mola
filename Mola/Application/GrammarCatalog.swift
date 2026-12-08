import Foundation

enum GrammarCatalog {
    static let lessons: [GrammarLesson] = [
        lesson(
            "sentence-agreement", .sentence, "主语和动词要一致", "先找真正的主语，再决定动词形式。", .foundation,
            "描述习惯、事实，或在较长主语后选择动词时。",
            "一般现在时中，第三人称单数主语通常用动词 -s/-es 形式；其他主语用原形。be 要随主语用 am/is/are。主语后的 of、with 等短语不会改变主语本身的单复数。",
            [
                pair("My sister studies in Bristol.", "我姐姐在布里斯托学习。", "My sisters study in Bristol.", "我的姐姐们在布里斯托学习。", "sister 是单数，用 studies；sisters 是复数，用 study。",
                     .init("studies", anchor: "sister"), .init("study", anchor: "sisters")),
                pair("The list of rooms is on the desk.", "房间清单在桌上。", "The rooms on the list are available.", "清单上的房间都可以使用。", "第一句主语是 list，第二句主语是 rooms。",
                     .init("is", anchor: "list"), .init("are", anchor: "rooms"))
            ],
            ["不要让离动词最近的名词替真正主语决定形式：The price of the tickets is high.", "错误：She work here. 正确：She works here."],
            [
                draft("The bus to the sports centre ___ every ten minutes.", ["leave", "leaves", "leaving"], 1, "主语是单数 the bus；to the sports centre 只说明路线，所以用 leaves。", "先找谁在执行 leave，不要只看紧挨动词的词。"),
                draft("Which sentence is correct?", ["The students needs more time.", "The students needing more time.", "The students need more time."], 2, "students 是复数，一般现在时使用 need；needing 不能独立充当此句谓语。", "students 是一个人还是多个人？"),
                draft("The colour of these walls ___ too dark.", ["is", "are", "be"], 0, "真正的主语是单数 colour，of these walls 是修饰语，所以用 is。", "删掉 of these walls，看看剩下的主语。")
            ],
            "写一句你身边某个人每天做的事，检查主语与动词。", "My neighbour walks to work every morning.", "我的邻居每天早晨走路上班。"
        ),
        lesson(
            "countable-quantities", .nouns, "可数、不可数与数量", "分清 a few books 和 a little information。", .foundation,
            "说明数量、索要信息，或描述学习材料时。",
            "可数名词可以用 a/an 和复数：a book / two books。information、advice 等通常不可数，不加 -s，也不直接用 a/an。a few 搭配可数复数，a little 搭配不可数；many 与 much 也有同样的数量类别区别。",
            [
                pair("I borrowed a few books.", "我借了几本书。", "I found a little information.", "我找到了一点信息。", "books 可以逐本计数；information 通常作为不可数名词。",
                     .init("a few", anchor: "books"), .init("a little", anchor: "information")),
                pair("She gave me two suggestions.", "她给了我两条建议。", "She gave me two pieces of advice.", "她给了我两条忠告。", "suggestion 可数；advice 需要 pieces of 等单位来计数。")
            ],
            ["错误：some informations。正确：some information。", "错误：an advice。正确：a piece of advice；不要只凭中文里的“一条”判断可数性。"],
            [
                draft("There is ___ information on the noticeboard.", ["a few", "many", "a little"], 2, "information 不可数，所以用 a little；a few 和 many 后接可数复数。", "information 能直接加 -s 吗？"),
                draft("Which phrase correctly means 两条建议?", ["two advices", "two pieces of advice", "two advice"], 1, "advice 通常不可数，需要用 pieces of 来表达条数。", "不可数名词可以借助一个可数的单位词。"),
                draft("We have ___ chairs for the visitors.", ["a few", "a little", "much"], 0, "chairs 是可数复数，用 a few。a little 和 much 通常修饰不可数名词。", "chairs 是可数复数。")
            ],
            "分别用 a few 和 a little 写一句准备出行的内容。", "I packed a few snacks and a little water.", "我装了几份零食和一点水。"
        ),
        lesson(
            "pronoun-reference", .pronouns, "代词指代要清楚", "区分主语、宾语和物主形式。", .foundation,
            "连续介绍一个人或物、避免重复名词时。",
            "代词要与所指对象保持一致。she/he/they 等作主语；her/him/them 等作宾语；her/his/their 等放在名词前表示所属。若同一句里有多个可能的指代对象，重复名字通常比含糊的代词更清楚。",
            [
                pair("Maya arrived early. She opened the door.", "玛雅很早就到了。她打开了门。", "I saw Maya and thanked her.", "我见到玛雅并感谢了她。", "She 是主语，her 在这里是 thanked 的宾语。",
                     .init("She", anchor: "Maya"), .init("her", anchor: "Maya")),
                pair("The students brought their notebooks.", "学生们带来了他们的笔记本。", "I handed the notebooks to them.", "我把笔记本交给了他们。", "their 修饰 notebooks，them 跟在介词 to 后作宾语。")
            ],
            ["错误：I called she. 正确：I called her.", "若 “Lina told Emma that she had won” 中 she 指谁不清楚，应改写为带名字的句子。"],
            [
                draft("Nora is in my class. ___ studies architecture.", ["Her", "She", "Hers"], 1, "空格是句子的主语，指代 Nora，应使用 She。", "这个位置需要能执行 studies 的主语形式。"),
                draft("The volunteers were tired, so we thanked ___.", ["their", "they", "them"], 2, "thanked 后需要宾语，指代复数 volunteers，使用 them。", "动词 thanked 后需要哪一类代词？"),
                draft("Which sentence clearly says that Emma won?", ["Lina told Emma that she had won.", "Lina told Emma that Emma had won.", "Lina told her that she had won."], 1, "重复 Emma 明确了获胜者；另外两句的 she 可能指不同的人。", "需要让读者不用猜测 she 指谁。")
            ],
            "介绍一个朋友，用主语代词与宾语代词各一次。", "Tariq lives nearby. He enjoys cycling, and I often ride with him.", "塔里克住在附近。他喜欢骑车，我经常和他一起骑行。"
        ),
        lesson(
            "past-vs-present-perfect", .tense, "过去时还是现在完成时", "用时间线区分已结束时间与截至现在的经历。", .developing,
            "讲经历、说明变化，或回答什么时候发生时。",
            "一般过去时描述已结束的过去时间里的事件，常与 yesterday、last year 等连用。现在完成时用 have/has + 过去分词，将过去的经历或结果联系到现在，通常不与明确结束的过去时间连用。since + 起点可用于持续到现在的状态。",
            [
                pair("I visited York last year.", "我去年去过约克。", "I have visited York twice.", "我到现在一共去过约克两次。", "last year 是结束的过去时间；第二句总结截至现在的经历。",
                     .init("visited", anchor: "last year"), .init("have visited", anchor: "twice")),
                pair("She lived here from 2020 to 2022.", "她在 2020 至 2022 年住在这里。", "She has lived here since 2020.", "她从 2020 年起一直住在这里。", "第一句居住期已结束；第二句状态延续到现在。")
            ],
            ["错误：I have finished it yesterday. 正确：I finished it yesterday.", "has 后用过去分词：has written，而不是 has wrote。"],
            [
                draft("We ___ the museum last Saturday.", ["have visited", "visited", "visit"], 1, "last Saturday 指明确结束的过去时间，所以用 visited。", "last Saturday 是否包含现在？"),
                draft("I still work here. I ___ here since 2021.", ["have worked", "worked yesterday", "am work"], 0, "工作从 2021 年持续到现在，用 have worked 与 since 2021。", "留意 still 和 since，它们说明这段状态尚未结束。"),
                draft("Which sentence describes experience up to now?", ["I visited Seoul in 2019.", "I am visiting Seoul next week.", "I have visited Seoul three times."], 2, "have visited ... three times 总结截至现在的经历；其他选项分别是明确过去与将来安排。", "寻找 have/has + 过去分词的结构，并检查时间意义。")
            ],
            "写一句截至现在的学习经历，再补一句具体过去时间。", "I have taken two online courses. I finished the second one last month.", "我到现在学过两门网课。第二门是在上个月学完的。"
        ),
        lesson(
            "questions-do-be", .questions, "提问时的 be 与 do", "用正确的助动词和语序问问题。", .foundation,
            "询问地点、习惯或活动安排时。",
            "含 be 的一般疑问句把 be 放在主语前：Is she ready? 一般现在时的其他实义动词常借助 do/does；does 后动词回到原形。特殊疑问词通常放在这些结构之前：Where does she work?",
            [
                pair("The library is open.", "图书馆开门了。", "Is the library open?", "图书馆开门了吗？", "句中已有 be，提问时直接把 is 提到主语前。",
                     .init("is", anchor: "library"), .init("Is", anchor: "library")),
                pair("Sam works on Fridays.", "萨姆每周五工作。", "Does Sam work on Fridays?", "萨姆每周五工作吗？", "does 已表达第三人称单数，后面的 work 用原形。")
            ],
            ["错误：Does she lives here? 正确：Does she live here?", "错误：Do you are ready? 正确：Are you ready?"],
            [
                draft("___ your teacher at the conference today?", ["Does", "Do", "Is"], 2, "at the conference 表示位置，句子需要 be：Is your teacher ...?", "这里没有另一个实义动词。"),
                draft("Where does your brother ___?", ["works", "work", "working"], 1, "does 后实义动词用原形 work。", "does 已承担人称和时态变化。"),
                draft("Choose the correct question.", ["Do they study together?", "Does they study together?", "Are they study together?"], 0, "主语 they 配 do；study 是实义动词，不能直接接在 are 后组成此一般现在时问题。", "先找主语 they，再判断 study 是 be 还是实义动词。")
            ],
            "写一个询问地点的问题和一个询问学习习惯的问题。", "Where is the study room? Do you study there every evening?", "自习室在哪里？你每晚都在那里学习吗？"
        ),
        lesson(
            "modals-advice", .modals, "建议、义务与禁止", "区分 should、must 与 don't have to。", .developing,
            "提出学习建议、解释规则或说明某事是否必要时。",
            "should 常用于建议；must 表示强烈的必要性或规则要求。mustn't 表示禁止，don't have to 表示没有必要，二者不能互换。情态动词后通常接动词原形，不加 to，也不随第三人称加 -s。",
            [
                pair("You should review your notes.", "你最好复习一下笔记。", "You must wear a helmet on this course.", "参加这门课程必须戴头盔。", "should 提建议；must 表达明确要求。",
                     .init("should"), .init("must")),
                pair("You mustn't park here.", "你不准在这里停车。", "You don't have to drive; we can walk.", "你不必开车；我们可以走路。", "mustn't 禁止行为；don't have to 只是说行为非必要。")
            ],
            ["错误：She should to rest. 正确：She should rest.", "“不必”不等于“不准”：don't have to 与 mustn't 意义不同。"],
            [
                draft("The sign says 'No photography'. You ___ take photos here.", ["don't have to", "mustn't", "should"], 1, "No photography 是禁止拍照，所以用 mustn't。", "这是没有必要，还是明确禁止？"),
                draft("Lunch is provided, so you ___ bring food.", ["mustn't", "shouldn't to", "don't have to"], 2, "已提供午餐意味着不必自带，不表示禁止自带。", "区分必要性与许可。"),
                draft("Choose a grammatical piece of advice.", ["You should sleep earlier.", "You should to sleep earlier.", "You should sleeps earlier."], 0, "should 后直接接动词原形 sleep。", "情态动词后的动词形式是什么？")
            ],
            "给备考的朋友一句建议，再说一件不必做的事。", "You should practise regularly, but you don't have to study all night.", "你应该规律练习，但不必整夜学习。"
        ),
        lesson(
            "comparatives", .comparison, "比较两个选择", "正确使用 -er、more 和 as ... as。", .foundation,
            "比较住处、交通、课程或图表中的两个对象时。",
            "不少短形容词用 -er + than，较长形容词常用 more + 形容词 + than。不要同时用 more 和 -er。as + 原级 + as 表示程度相同；not as ... as 表示不如。比较时要让两边对象对应。",
            [
                pair("The train is faster than the bus.", "火车比公交车快。", "The train is more comfortable than the bus.", "火车比公交车舒适。", "fast 常用 faster；comfortable 用 more comfortable。",
                     .init("faster than"), .init("more comfortable than")),
                pair("This room is as quiet as the other one.", "这个房间和另一个一样安静。", "This room is not as quiet as the other one.", "这个房间不如另一个安静。", "as ... as 中间使用形容词原级 quiet。")
            ],
            ["错误：more cheaper。正确：cheaper。", "错误：as easier as。正确：as easy as。"],
            [
                draft("Cycling is ___ than taking a taxi.", ["more cheap", "cheaper", "cheapest"], 1, "比较两个交通选择，用 cheaper than；不同时加 more。", "cheap 的常见比较级用 -er。"),
                draft("The new timetable is ___ than the old one.", ["more convenient", "convenienter", "most convenient"], 0, "convenient 通常用 more convenient；than 提示这里是比较级。", "较长形容词通常借助 more。"),
                draft("My new desk is as ___ as the old one.", ["larger", "largest", "large"], 2, "as ... as 中间使用原级 large。", "这种结构需要形容词原级。")
            ],
            "比较两种你常用的交通方式，给出一个具体差异。", "The metro is more reliable than the bus during rush hour.", "高峰时段，地铁比公交车更可靠。"
        ),
        lesson(
            "at-on-in", .prepositions, "时间前的 at、on、in", "把时刻、日期和较长时间段分开。", .foundation,
            "安排见面、课程、旅行或描述事情发生的时间时。",
            "at 常用于具体时刻，例如 at 8:30；on 用于具体日期与星期，例如 on Monday；in 用于月份、年份、季节等较长时间段。具体某一天的早晨用 on Monday morning；泛指早晨用 in the morning。",
            [
                pair("The talk starts at nine.", "讲座九点开始。", "The talk is on Tuesday.", "讲座在周二。", "时刻用 at；星期用 on。",
                     .init("at", anchor: "nine"), .init("on", anchor: "Tuesday")),
                pair("I exercise in the morning.", "我在早晨锻炼。", "The interview is on Friday morning.", "面试在周五早晨。", "一旦明确到某一天的早晨，就用 on。")
            ],
            ["错误：in Monday。正确：on Monday。", "next、last、this 等直接限定时间时通常不加这些介词：next week，而不是 in next week。"],
            [
                draft("The workshop begins ___ 2:15 p.m.", ["on", "in", "at"], 2, "2:15 p.m. 是具体时刻，使用 at。", "把时间判断为时刻、某一天或较长时间段。"),
                draft("Our exam is ___ Wednesday morning.", ["on", "in", "at"], 0, "明确到周三早晨，属于特定的一天，用 on。", "morning 前是否有明确的星期？"),
                draft("The new library opened ___ September.", ["at", "in", "on"], 1, "September 是月份，用 in；若给出具体日期则通常用 on。", "这里只说明月份，没有具体哪一天。")
            ],
            "写一个带星期和具体时刻的学习安排。", "Our study group meets on Thursdays at six.", "我们的学习小组每周四六点碰面。"
        ),
        lesson(
            "verb-ing-to", .verbPatterns, "动词后的 -ing 与 to do", "记住常见搭配，再区分习惯和计划。", .developing,
            "谈兴趣、计划或描述避免做某事时。",
            "enjoy、avoid、finish 等后面常接 -ing 形式；decide、plan、hope 等后面常接 to + 动词原形。不同动词有不同搭配，不能只看中文意思。有些动词可接两种结构，但意义可能不同，需要连同语境学习。",
            [
                pair("I enjoy reading on the train.", "我喜欢在火车上读书。", "I plan to read this report tonight.", "我计划今晚读这份报告。", "enjoy 后接 reading；plan 后接 to read。",
                     .init("enjoy reading"), .init("plan to read")),
                pair("She avoided taking the crowded bus.", "她避开了那班拥挤的公交车。", "She decided to take an earlier bus.", "她决定坐更早的一班公交车。", "avoid 后接 -ing；decide 后接 to do。")
            ],
            ["错误：enjoy to swim。正确：enjoy swimming。", "错误：decide going。正确：decide to go。"],
            [
                draft("I enjoy ___ new recipes at weekends.", ["to try", "trying", "try"], 1, "enjoy 后面用 -ing 形式，因此选 trying。", "回忆 enjoy 的常见动词搭配。"),
                draft("They decided ___ a smaller apartment.", ["renting", "rent", "to rent"], 2, "decide 后接 to + 动词原形，表示作出的决定。", "decide 后是 -ing 还是 to do？"),
                draft("We should avoid ___ during the presentation.", ["talking", "to talk", "talk"], 0, "avoid 后接 -ing；should 后的原形是 avoid，不是后面的 talking。", "先看紧接 talking 的动词 avoid。")
            ],
            "说一个你喜欢做的活动，再写下一次的具体计划。", "I enjoy cooking, and I plan to make soup tomorrow.", "我喜欢做饭，计划明天做汤。"
        ),
        lesson(
            "passive-process", .passive, "用被动描述过程", "关注事物如何被处理，而非谁来处理。", .developing,
            "描述生产、回收、实验流程，或执行者不重要时。",
            "被动语态的基本形式是 be + 过去分词。be 表达时态并与主语一致：is collected / was collected / are collected。主动句的动作接受者成为被动句主语；执行者必要时用 by 引出，也可以省略。",
            [
                pair("Workers sort the bottles.", "工人们把瓶子分类。", "The bottles are sorted by workers.", "瓶子由工人们分类。", "动作相同，被动句把 bottles 放在关注中心。",
                     .init("sort", anchor: "Workers"), .init("are sorted", anchor: "bottles")),
                pair("The water is heated every morning.", "这些水每天早晨都会被加热。", "The water was heated before the test.", "测试前这些水被加热过。", "is 与 was 区分日常过程和过去的具体步骤。")
            ],
            ["错误：The paper recycled. 正确：The paper is recycled.", "被动要用过去分词：is made，不是 is make。"],
            [
                draft("In this factory, the boxes ___ before delivery.", ["are checked", "is checked", "are check"], 0, "复数主语 boxes 配 are，被动结构使用过去分词 checked。", "检查 be 的单复数和后面的过去分词。"),
                draft("The bridge ___ in 1998.", ["is build", "was built", "was build"], 1, "1998 是过去，单数 bridge 用 was；build 的过去分词是 built。", "过去的被动需要 was/were + 过去分词。"),
                draft("Which sentence focuses on the recycling process?", ["People recycling glass.", "Glass recycles the workers.", "Glass is cleaned and crushed."], 2, "Glass 是动作接受者；is cleaned and crushed 用被动清楚描述处理步骤。", "玻璃是执行清洗，还是接受清洗？")
            ],
            "用两句被动语态描述一种简单的处理流程。", "The fruit is washed. Then it is cut into small pieces.", "水果先被清洗，然后被切成小块。"
        ),
        lesson(
            "relative-clauses", .clauses, "用定语从句补充信息", "用 who、which、that 把名词说明白。", .extending,
            "解释是哪一个人或物，减少短句重复时。",
            "限定性定语从句紧跟被修饰名词，帮助确定是哪一个。who 可指人；which 可指物；that 在许多限定性从句中可代替二者。关系词作从句主语时不再重复 he/she/it/they。本课先练关系词作主语的从句。",
            [
                pair("The tutor teaches biology. She helped me.", "那位导师教生物。她帮助了我。", "The tutor who teaches biology helped me.", "那位教生物的导师帮助了我。", "who 作 teaches 的主语，连接两句中重复的人。",
                     .init("She", anchor: "tutor"), .init("who teaches biology", anchor: "tutor")),
                pair("I chose a course. It includes fieldwork.", "我选了一门课程。它包含实地工作。", "I chose a course that includes fieldwork.", "我选了一门包含实地工作的课程。", "that 作 includes 的主语，所以不再加 it。")
            ],
            ["错误：the person who he helped me。正确：the person who helped me。", "被修饰名词和从句应靠近，否则读者可能误判在说明哪个对象。"],
            [
                draft("The researcher ___ studies birds will give a talk.", ["which", "who", "where"], 1, "researcher 指人，关系词在从句中作 studies 的主语，因此用 who。", "被修饰的名词是人还是物？"),
                draft("Choose the correct sentence.", ["I need a laptop that it runs quietly.", "I need a laptop who runs quietly.", "I need a laptop that runs quietly."], 2, "that 指 laptop 并作 runs 的主语，不再重复 it。", "关系词本身是否已经充当从句主语？"),
                draft("In 'The bus that stops here goes to the station', what does 'that stops here' describe?", ["the bus", "the station", "here"], 0, "从句紧跟 the bus，说明是哪一辆公交车。", "找出定语从句前被说明的名词。")
            ],
            "用一个定语从句描述你喜欢的课程或地方。", "I prefer courses that include practical projects.", "我更喜欢包含实践项目的课程。"
        ),
        lesson(
            "trends-comparison", .application, "准确描述变化与对比", "分清 rise to、rise by，并避免把相关写成因果。", .extending,
            "描述图表中的变化、比较两个数据，或写论证句时。",
            "描述数值变化时，rise/fall to 后接最终值，rise/fall by 后接变化量；from ... to ... 给出起点和终点。两个对象对比可用 while；单凭两项数据同时变化，不能直接断言一项导致另一项。",
            [
                pair("Attendance rose from 40 to 55.", "到场人数从 40 增至 55。", "Attendance rose by 15.", "到场人数增加了 15。", "55 是终点，15 是变化量；to 和 by 不能互换。",
                     .init("from 40 to 55"), .init("by 15")),
                pair("Bus use increased, while car use fell.", "公交使用量增加，而汽车使用量减少。", "Bus use increased because fares fell.", "公交使用量增加，因为票价下降了。", "while 只作对比；because 增加了因果判断，必须有支持该原因的材料。")
            ],
            ["从 20 增至 30 是 rose to 30 或 rose by 10，不是 rose by 30。", "数字本身只支持趋势或对比时，不要擅自补充 because 所引导的原因。"],
            [
                draft("The number changed from 60 to 80. It rose ___ 20.", ["to", "by", "from"], 1, "20 是增加量 80 − 60，所以用 by；最终值 80 才放在 to 后。", "空格后的数字是最终值还是差值？"),
                draft("Sales fell from 90 to 70. Which statement is accurate?", ["Sales fell by 70.", "Sales fell to 20.", "Sales fell by 20."], 2, "减少量为 90 − 70 = 20；最终值是 70。", "先算变化量，再匹配 by 或 to。"),
                draft("A chart only shows cycling rising and car use falling. Which sentence stays within this evidence?", ["Cycling rose, while car use fell.", "Cycling rose because car use fell.", "Cycling rose because fuel became expensive."], 0, "while 陈述图表中的对比；两个 because 句额外作出了图表没有提供依据的因果判断。", "题干只给出了趋势，没有解释原因。")
            ],
            "假设人数从 25 增至 40，分别用 to 和 by 描述。", "The number rose to 40. It increased by 15.", "人数增至 40，增加了 15。"
        )
    ] + ImportedGrammarCatalog.lessons

    static func lesson(id: String) -> GrammarLesson? { lessons.first { $0.id == id } }

    static func matching(search: String, difficulty: GrammarDifficulty?) -> [GrammarLesson] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return lessons.filter { lesson in
            (difficulty == nil || lesson.difficulty == difficulty) &&
            (query.isEmpty || [lesson.title, lesson.summary, lesson.category.title, lesson.rule].joined(separator: " ").localizedCaseInsensitiveContains(query))
        }
    }

    private struct Draft {
        let prompt: String
        let options: [String]
        let correct: Int
        let explanation: String
        let hint: String
    }

    private static func draft(_ prompt: String, _ options: [String], _ correct: Int, _ explanation: String, _ hint: String) -> Draft {
        Draft(prompt: prompt, options: options, correct: correct, explanation: explanation, hint: hint)
    }

    /// A shorter comparison for the published compound example. Check the snapshot text
    /// so a future content revision keeps its own examples and translations.
    static func featuredExample(for lesson: GrammarLesson) -> GrammarExamplePair? {
        guard let first = lesson.examples.first else { return nil }
        if lesson.id == "br-grammar-sv-agreement-core",
           first.first == "The depot opens at six and the offices open at nine." {
            return pair("The depot opens at six.", "车站六点开放。", "The offices open at nine.", "办公室九点开放。",
                        "这里的 the depot 是第三人称单数，所以用 opens。",
                        .init("opens", anchor: "depot"), .init("open", anchor: "offices"))
        }
        if first.firstFocus == nil, let current = Self.lesson(id: lesson.id),
           current.version == lesson.version, let authored = current.examples.first, authored.firstFocus != nil,
           authored.first == first.first, authored.second == first.second {
            var annotated = first
            annotated.firstFocus = authored.firstFocus
            annotated.secondFocus = authored.secondFocus
            return annotated
        }
        return first
    }

    private static func pair(_ first: String, _ firstTranslation: String, _ second: String, _ secondTranslation: String,
                             _ explanation: String, _ firstFocus: GrammarExampleFocus? = nil,
                             _ secondFocus: GrammarExampleFocus? = nil) -> GrammarExamplePair {
        GrammarExamplePair(first: first, firstTranslation: firstTranslation, second: second, secondTranslation: secondTranslation,
                           explanation: explanation, firstFocus: firstFocus, secondFocus: secondFocus)
    }

    private static func lesson(
        _ id: String, _ category: GrammarCategory, _ title: String, _ summary: String, _ difficulty: GrammarDifficulty,
        _ useWhen: String, _ rule: String, _ examples: [GrammarExamplePair], _ mistakes: [String], _ questions: [Draft],
        _ transferPrompt: String, _ transferExample: String, _ transferTranslation: String
    ) -> GrammarLesson {
        GrammarLesson(
            id: id, version: 1, category: category, title: title, summary: summary, difficulty: difficulty,
            useWhen: useWhen, rule: rule, examples: examples, commonMistakes: mistakes,
            questions: questions.enumerated().map { index, item in
                GrammarQuestion(id: "\(id)-q\(index + 1)", prompt: item.prompt,
                                options: item.options.enumerated().map { offset, text in .init(id: "option-\(offset)", text: text) },
                                correctOptionID: "option-\(item.correct)", explanation: item.explanation, hint: item.hint)
            },
            transferPrompt: transferPrompt, transferExample: transferExample, transferTranslation: transferTranslation
        )
    }
}
