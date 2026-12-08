import Foundation

enum ArticleCatalog {
    static let articles: [ArticleContent] = [sharedTable, twentyMinutes, campusGarden, meetingNote, quietPhone, coolerStreet]

    static func article(id: String) -> ArticleContent? { articles.first { $0.id == id } }

    private static func paragraph(_ id: String, _ text: String, _ translation: String, _ note: String) -> ArticleParagraph {
        ArticleParagraph(id: id, text: text, translation: translation, note: note)
    }

    private static func expression(_ text: String, _ note: String, _ paragraph: String, entry: String?) -> ArticleExpression {
        ArticleExpression(id: text.lowercased().replacingOccurrences(of: " ", with: "-"), text: text,
                          note: note, paragraphID: paragraph, vocabularyEntryID: entry)
    }

    private static func question(_ id: String, _ prompt: String, _ options: [String], correct: Int,
                                 paragraph: String, evidence: String, explanation: String) -> ArticleQuestion {
        ArticleQuestion(id: id, prompt: prompt, options: options, correctIndex: correct,
                        evidenceParagraphID: paragraph, evidence: evidence, explanation: explanation)
    }

    static let sharedTable = ArticleContent(
        id: "article-shared-table", version: 1, title: "A Table for Everyone", difficulty: .a2, topic: .dailyLife,
        paragraphs: [
            paragraph("p1", "Every Saturday morning, a small table appears outside our building. It is not a shop. Our neighbours put things on it that they do not need. There may be a blue cup, a children's book, or a bag of apples. A sign says, 'Take something you can use.' Nothing on the table has a price.",
                      "每个星期六早上，我们楼外都会出现一张小桌子。它不是商店。邻居把自己不需要的东西放在上面，可能是蓝色杯子、儿童读物或一袋苹果。牌子上写着：拿走你用得上的东西。桌上的东西都没有标价。",
                      "Every Saturday 表示反复发生的事情，因此描述日常活动时用一般现在时。"),
            paragraph("p2", "Last week, I left two clean plates there. An hour later, a new neighbour took them for her kitchen. She brought some flowers in return. Several residents stopped to talk about the flowers. Before that morning, I knew their faces, but I did not know their names. Now we say hello when we meet.",
                      "上周我放了两个干净的盘子。一小时后，一位新邻居把它们拿回厨房，又送来一些花。几位居民停下来聊起这些花。此前我认识他们的脸，却不知道名字。现在见面时，我们会互相打招呼。",
                      "Last week 与 Before that morning 把叙述移到过去；in return 表示作为回报。"),
            paragraph("p3", "The table is available until noon. At twelve, we take any remaining things inside. We keep the area tidy because everyone uses the entrance. The table is simple, but it helps us share more than cups and books. We also share time and conversation.",
                      "桌子开放到中午。十二点时，我们把剩下的东西搬回室内。因为大家都要经过入口，我们会保持整洁。桌子很简单，但大家分享的不只是杯子和书，还有时间和交谈。",
                      "more than 在这里表示“不只是”；until noon 表示持续到中午。")
        ],
        expressions: [expression("residents", "居民；文中指住在这栋楼的人。", "p2", entry: "residents"),
                      expression("available", "可使用的；这里指共享桌开放的时间。", "p3", entry: "available"),
                      expression("in return", "作为回报。", "p2", entry: nil)],
        grammarLinks: [ArticleGrammarLink(lessonID: "sentence-agreement", paragraphID: "p1", explanation: "a small table appears：单数主语搭配 appears；Our neighbours put：复数主语用 put。")],
        questions: [
            question("q1", "Why did the new neighbour bring flowers?", ["To sell them.", "To give something back.", "To decorate a shop."], correct: 1, paragraph: "p2", evidence: "She brought some flowers in return.", explanation: "in return 说明花是对得到盘子的回馈，原文没有买卖。"),
            question("q2", "What happens at noon?", ["The residents put the remaining things inside.", "A shop opens.", "Everything gets a price."], correct: 0, paragraph: "p3", evidence: "At twelve, we take any remaining things inside.", explanation: "十二点收起剩余物品，桌子不再继续开放。")
        ], sourceName: "雅思魔啦原创学习短文 · v0.7"
    )

    static let twentyMinutes = ArticleContent(
        id: "article-twenty-minutes", version: 1, title: "Twenty Minutes After Dinner", difficulty: .a2, topic: .learning,
        paragraphs: [
            paragraph("p1", "I used to study English only on Sunday. I opened my notebook, read a long list of words, and felt tired after an hour. By Wednesday, I could remember very few of them. This month, I have a different schedule. I study for twenty minutes after dinner, when the kitchen is quiet and my phone is in another room.",
                      "我以前只在星期日学英语。我打开笔记本，读一长串单词，一个小时后就累了。到了星期三，能记住的已经很少。这个月我的安排不同：晚饭后学二十分钟，那时厨房很安静，手机也放在另一间屋里。",
                      "used to 表示过去经常做、现在改变了的事；after dinner 说明时间。"),
            paragraph("p2", "First, I revise five words from an earlier lesson. I cover their meanings and try to say a short sentence with each word. If I cannot remember one, I look at an example and try again later. Then I read a short paragraph. I do not stop at every new word; I first try to understand the main idea.",
                      "首先，我复习以前课上的五个单词。遮住释义后，我试着用每个词说一句短句。想不起时就看例句，稍后再试。然后我读一小段文字，不在每个生词处停下来，而是先理解大意。",
                      "try to do 表示尝试完成某事；do not stop 表示现在的习惯。"),
            paragraph("p3", "Before I finish, I write one question for tomorrow. The question gives my next lesson a clear beginning. Some evenings are busy, so I study for only ten minutes. A short session still helps me return to English regularly. My plan is small enough to fit an ordinary day.",
                      "结束前，我会给明天写下一个问题，让下一次学习有清楚的开头。有些晚上很忙，我就只学十分钟。短时间学习仍能帮助我经常接触英语。这个计划足够小，普通的一天也能安排得下。",
                      "enough to do 表示足够……从而能够做某事；这里强调计划切合日常生活。")
        ],
        expressions: [expression("schedule", "学习日程、安排。", "p1", entry: "schedule"),
                      expression("revise", "复习已经学过的内容。", "p2", entry: "revise"),
                      expression("main idea", "一段文字的主要意思。", "p2", entry: nil)],
        grammarLinks: [ArticleGrammarLink(lessonID: "verb-ing-to", paragraphID: "p2", explanation: "try to say 和 try to understand 都用 try + to + 动词原形，表示努力做某事。")],
        questions: [
            question("q1", "What does the writer do before reading?", ["Studies a long list for an hour.", "Checks the phone.", "Tries to recall five words."], correct: 2, paragraph: "p2", evidence: "First, I revise five words from an earlier lesson.", explanation: "先复习已有词汇，再读短段落；文中明确用了 First 和 Then。"),
            question("q2", "Why does the writer leave a question?", ["To make tomorrow's start easier.", "To test a neighbour.", "To avoid reading."], correct: 0, paragraph: "p3", evidence: "The question gives my next lesson a clear beginning.", explanation: "留一个问题是为下一次学习建立明确起点。")
        ], sourceName: "雅思魔啦原创学习短文 · v0.7"
    )

    static let campusGarden = ArticleContent(
        id: "article-campus-garden", version: 1, title: "The Garden Behind the Library", difficulty: .b1, topic: .campus,
        paragraphs: [
            paragraph("p1", "Behind the university library, there used to be an empty strip of land. Students crossed it on their way to class, but almost nobody stayed there. Last spring, a student group suggested turning it into a small garden. The university agreed to provide water and basic equipment. The group had to find volunteers and prepare a plan for looking after the plants during the holidays.",
                      "大学图书馆后曾有一片空地。学生上课时从中穿过，却几乎没人停留。去年春天，一个学生团体建议把它改成小花园。学校同意提供水和基本设备，学生团体则要招募志愿者，并制定假期照看植物的计划。",
                      "equipment 是不可数名词；basic equipment 指基本设备，不说 equipments。"),
            paragraph("p2", "At first, everyone wanted to choose the flowers. Fewer people were interested in carrying soil or checking the water supply. To share the work fairly, the group created a weekly list of small jobs. Students could reserve a twenty-minute slot between lectures. Each job included clear instructions, so beginners could help without knowing much about gardening. A nearby café also offered used coffee grounds for the soil, which reduced the amount of material the group needed to buy.",
                      "起初大家都想挑花，愿意搬土或检查供水的人却少。为公平分担工作，小组列出每周的小任务，学生可在课间预约二十分钟。每项工作都有清楚说明，初学者也能帮忙。附近咖啡馆还提供用过的咖啡渣，用于土壤，减少了采购量。",
                      "Fewer people 比较人数；a twenty-minute slot 是二十分钟时段，修饰语中的 minute 用单数。"),
            paragraph("p3", "By autumn, the garden had become a place to sit and talk. It was not a large project, and several plants failed in the summer heat. However, the volunteers kept notes about what happened and changed their planting choices. The most useful result was not a perfect flower bed. It was a simple system that helped busy people work together, even when they could only offer a little time.",
                      "到了秋天，花园成了坐下来聊天的地方。项目不大，有些植物没能熬过酷暑，但志愿者记下情况并调整种植选择。最有用的成果并非完美花坛，而是一套简单机制，让忙碌的人即使只能抽出一点时间，也可以合作。",
                      "even when 表示即使在某种情况下；全文最后点明项目带来的合作经验。")
        ],
        expressions: [expression("equipment", "设备，为不可数名词。", "p1", entry: "equipment"),
                      expression("reserve", "预留、预约一个时段。", "p2", entry: "reserve")],
        grammarLinks: [ArticleGrammarLink(lessonID: "countable-quantities", paragraphID: "p1", explanation: "equipment 和 water 按不可数名词使用；volunteers 和 plants 可以计数。"),
                       ArticleGrammarLink(lessonID: "relative-clauses", paragraphID: "p3", explanation: "a simple system that helped busy people：that 从句进一步说明 system 的作用。")],
        questions: [
            question("q1", "What made it easier for beginners to volunteer?", ["They could choose any plant.", "Every job had clear instructions.", "They did not have to do any work."], correct: 1, paragraph: "p2", evidence: "Each job included clear instructions, so beginners could help without knowing much about gardening.", explanation: "清楚的工作说明降低了对园艺经验的要求。"),
            question("q2", "What does the writer see as the main benefit?", ["A way for busy people to cooperate.", "A garden with no failed plants.", "A new business for selling flowers."], correct: 0, paragraph: "p3", evidence: "It was a simple system that helped busy people work together", explanation: "结尾强调可持续的合作方式，而非植物完全成功。")
        ], sourceName: "雅思魔啦原创学习短文 · v0.7"
    )

    static let meetingNote = ArticleContent(
        id: "article-meeting-note", version: 1, title: "A Note Before the Meeting", difficulty: .b1, topic: .work,
        paragraphs: [
            paragraph("p1", "When Maya joined a small design company, the Monday meeting often lasted more than an hour. People described every task they had worked on, while important decisions were left until the end. Maya noticed that quieter colleagues rarely spoke before the meeting finished. She suggested a small change: everyone should send a short note before Monday morning. The note would list one result, one problem, and one question that needed a decision.",
                      "玛雅加入一家小设计公司时，周一会议常超过一小时。大家逐一描述任务，重要决定却留到最后。她发现安静的同事往往来不及发言，于是建议周一早上之前每人提交简短便条，列出一项成果、一个问题和一个需要决定的事项。",
                      "should send 用情态动词提出建议；one result, one problem, one question 构成平行结构。"),
            paragraph("p2", "The first week was not completely successful. Some notes were too long, and two arrived after the deadline. Rather than adding a complicated form, the team agreed on a limit of six lines. They also moved the deadline to Friday afternoon, when people still remembered the week's work. During the meeting, the manager used the questions to choose what to discuss. General updates stayed in the shared notes, where colleagues could read them later.",
                      "第一周并不完全顺利：有些便条太长，两份逾期。团队没有增加复杂表格，而是约定最多六行，并把截止时间调到周五下午，那时大家还记得本周工作。会上，经理根据问题选择讨论事项，一般进展留在共享便条中供稍后阅读。",
                      "Rather than 后面引出未采用的做法；where 从句说明大家可以在共享便条中查阅。"),
            paragraph("p3", "After a month, the meetings were shorter, but time was not the only improvement. More colleagues offered feedback because they could prepare their ideas in advance. Maya still wanted the team to review the new routine. A short meeting is useful only if people leave knowing what to do next. At the end of each session, the manager therefore named a person and a date for every agreed action.",
                      "一个月后，会议变短了，但改善不只有省时。因为能提前准备，更多同事给出反馈。玛雅仍希望团队复查新流程：只有离开时知道下一步做什么，短会才有用。因此每次会议结束，经理都为约定行动指明负责人和日期。",
                      "only if 表示必要条件：只有知道下一步行动，短会才有价值。")
        ],
        expressions: [expression("deadline", "必须完成或交付某事的截止时间。", "p2", entry: "deadline"),
                      expression("feedback", "对工作或想法的反馈意见。", "p3", entry: "feedback"),
                      expression("in advance", "提前。", "p3", entry: nil)],
        grammarLinks: [ArticleGrammarLink(lessonID: "modals-advice", paragraphID: "p1", explanation: "everyone should send a short note 用 should 提出改善会议的建议。")],
        questions: [
            question("q1", "Why was the deadline moved to Friday?", ["There were no tasks on Friday.", "People could still remember their work clearly.", "The manager cancelled Monday meetings."], correct: 1, paragraph: "p2", evidence: "when people still remembered the week's work", explanation: "新时间让记录更接近实际工作；并不是取消了会议。"),
            question("q2", "What must a useful short meeting achieve?", ["Everyone speaks for the same time.", "All notes are read aloud.", "People understand their next actions."], correct: 2, paragraph: "p3", evidence: "A short meeting is useful only if people leave knowing what to do next.", explanation: "only if 指出必要条件：会后知道下一步做什么。")
        ], sourceName: "雅思魔啦原创学习短文 · v0.7"
    )

    static let quietPhone = ArticleContent(
        id: "article-quiet-phone", version: 1, title: "Testing a Quieter Phone", difficulty: .b2, topic: .technology,
        paragraphs: [
            paragraph("p1", "When a group of friends noticed how often they checked their phones while working, they decided to run a small experiment. For one week, they kept their usual notification settings. For the following week, they switched off alerts from shopping and social media apps, while leaving calls and messages from close contacts available. Each evening, they wrote down how often they had felt distracted and whether they had missed anything important. They wanted to test a manageable change rather than give up their phones entirely. Nobody was asked to install a monitoring app or share private messages with the group.",
                      "一群朋友注意到工作时频繁看手机，便做了一个小实验。第一周保留原有通知设置，第二周关闭购物和社交应用的提醒，仍保留亲近联系人的来电和消息。每晚记录分心情况与是否漏掉重要信息。他们想测试可执行的小改变，而不是彻底不用手机；也不要求安装监控应用或分享私人消息。",
                      "while 在这里表示两种设置同时存在；rather than 说明实验范围是调整提醒。"),
            paragraph("p2", "Most participants reported fewer interruptions during the second week. However, the group was careful about treating this result as strong evidence. The weeks were not equally busy, and people knew which settings they were using. Their expectations might have influenced their reports. One friend also pointed out that the number of alerts was not the only factor: an unfinished task could make any message feel distracting. To explore this, they agreed to record the kind of work they were doing in a future trial. They would keep the notes brief enough to complete consistently, since detailed diaries might create another interruption.",
                      "多数人报告第二周受到的打扰更少，但大家谨慎看待证据：两周忙碌程度不同，参与者也知道设置可能有用，预期或许影响报告。一位朋友指出，通知数量不是唯一因素，没完成的任务可能使任何消息都显得扰人。未来试验准备记录工作类型，同时让记录足够简短，避免日记本身造成打扰。",
                      "might have influenced 表示对过去可能发生影响的推测；was not the only factor 提醒注意其他变量。"),
            paragraph("p3", "The experiment did not prove that one set of phone settings would suit everyone. It did help the friends identify alerts they rarely needed. Several kept the quieter settings, while others restored selected notifications because their jobs required quick replies. Their practical conclusion was to review alerts individually and observe the effects over time. A useful digital habit, they decided, should respond to a person's work and relationships rather than follow a rule simply because it sounds efficient.",
                      "实验没有证明某套设置适合所有人，却帮助大家找到很少需要的通知。有些人保留安静设置，另一些人因工作需快速回复而恢复部分提醒。实际结论是逐个检查通知并持续观察。有效的数字习惯应适应个人工作与关系，不能只因为一条规则听起来高效就照搬。",
                      "while 也可连接对比；respond to 表示适应或回应需要。")
        ],
        expressions: [expression("evidence", "支持某项判断的证据，不等于已经证明。", "p2", entry: "evidence"),
                      expression("factor", "影响结果的因素。", "p2", entry: "factor"),
                      expression("over time", "随着时间推移，在一段时间内。", "p3", entry: nil)],
        grammarLinks: [ArticleGrammarLink(lessonID: "comparatives", paragraphID: "p2", explanation: "fewer interruptions 比较可数的打扰次数；比较结果仍需要考虑两周条件是否相同。"),
                       ArticleGrammarLink(lessonID: "pronoun-reference", paragraphID: "p2", explanation: "this result 指第二周打扰更少的报告；Their expectations 中 Their 指参与者。")],
        questions: [
            question("q1", "Why was the result not treated as firm proof?", ["The two weeks had different conditions.", "Every participant missed an urgent call.", "No one changed any settings."], correct: 0, paragraph: "p2", evidence: "The weeks were not equally busy, and people knew which settings they were using.", explanation: "工作量不同与知晓设置都可能影响结果，不能只把差异归因于通知设置。"),
            question("q2", "Which conclusion best matches the final paragraph?", ["Everyone should disable all messages.", "People should choose settings that fit their needs.", "Detailed diaries are always necessary."], correct: 1, paragraph: "p3", evidence: "should respond to a person's work and relationships", explanation: "结论强调个人情境，不是一套设置适合所有人。")
        ], sourceName: "雅思魔啦原创学习短文 · v0.7；文中小组为虚构学习情境"
    )

    static let coolerStreet = ArticleContent(
        id: "article-cooler-street", version: 1, title: "More Than a Row of Trees", difficulty: .b2, topic: .environment,
        paragraphs: [
            paragraph("p1", "A neighbourhood council wanted to make the walk from a housing estate to the bus stop more comfortable in summer. Its first proposal was to plant a row of trees along the pavement. At a public meeting, residents welcomed the idea but asked practical questions. Would the branches block the street lights? Could wheelchairs still pass easily? Who would water the young trees before their roots were established? These questions changed the discussion from how many trees could be planted to how the whole street would be used. The council invited a maintenance worker and a wheelchair user to join the next site visit.",
                      "社区议事会想让住宅区到公交站的夏日步行更舒适，最初提出在人行道种一排树。居民欢迎，但问到树枝是否挡灯、轮椅能否通行、幼树由谁浇水。这些问题使讨论从“种多少树”转向“整条街如何使用”。议事会邀请养护工人和轮椅使用者参与下一次现场走访。",
                      "would 在问题中讨论未来设想；how many 与 how the whole street would be used 形成关注点的变化。"),
            paragraph("p2", "The revised plan combined a smaller number of trees with seats near existing shade. Space was left around crossings, and planting beds were placed where they would not narrow the busiest part of the pavement. The council also set aside money to maintain the new green space for several years. This made the initial proposal look less impressive on a poster, but it addressed problems that a photograph of newly planted trees would not show. Residents were told that some disruption would be unavoidable during construction, and the planned walking route was displayed before work began.",
                      "修订方案减少树木数量，并在现有阴凉处设置座椅；路口留出空间，花坛避开最忙的通行区域。还预留了多年养护费用。海报上的效果可能不如最初方案显眼，但解决了新栽树照片展示不出的实际问题。施工难免带来干扰，因此提前公开了临时步行路线。",
                      "was left、were placed、were told 都强调被采取的安排，适合观察被动语态。"),
            paragraph("p3", "After the first summer, the council asked people where they actually stopped to rest. Several seats were popular, while one remained almost unused because it faced a noisy delivery area. Moving that seat cost far less than replacing the entire design. The project suggested that a comfortable street depends on continued observation as well as an attractive plan. Trees can be part of the answer, but their benefits depend on location, care, and the daily needs of the people who share the space.",
                      "第一个夏天后，议事会询问居民实际在哪里休息。几处座椅很受欢迎，另有一处因朝向嘈杂的卸货区几乎无人使用。搬动座椅远比推翻整体设计便宜。这个项目说明，舒适街道既需要好设计，也需要持续观察；树木有帮助，但效果取决于位置、照料及使用者的日常需求。",
                      "as well as 表示除……之外也；who share the space 的定语从句修饰 people。")
        ],
        expressions: [expression("maintain", "持续维护、养护。", "p2", entry: "maintain"),
                      expression("green space", "绿地。", "p2", entry: "green-space"),
                      expression("set aside", "留出时间、资金或资源。", "p2", entry: nil)],
        grammarLinks: [ArticleGrammarLink(lessonID: "passive-process", paragraphID: "p2", explanation: "Space was left 与 planting beds were placed 用被动语态说明空间如何安排。"),
                       ArticleGrammarLink(lessonID: "relative-clauses", paragraphID: "p3", explanation: "the people who share the space：who 从句说明是共同使用这片空间的人。")],
        questions: [
            question("q1", "What changed after the public meeting?", ["The council considered how people would use the street.", "Residents rejected all trees.", "Wheelchairs were banned from the route."], correct: 0, paragraph: "p1", evidence: "how the whole street would be used", explanation: "居民的具体问题把讨论扩展到通行、养护与日常使用。"),
            question("q2", "Why was one seat rarely used?", ["It was too far from every tree.", "It faced a noisy delivery area.", "It had already been removed."], correct: 1, paragraph: "p3", evidence: "it faced a noisy delivery area", explanation: "原文给出的原因是面对嘈杂卸货区，而不是其他推测。")
        ], sourceName: "雅思魔啦原创学习短文 · v0.7；文中社区为虚构学习情境"
    )
}
