import Foundation

enum WritingCatalog {
    static let tasks: [WritingTask] = [
        task(
            "study-spaces", "公共学习空间", .opinion,
            "Some cities are considering using more of their public budget to provide free study spaces instead of building additional sports facilities.",
            "To what extent do you agree or disagree with this proposal?",
            ["提出清楚的同意程度。", "解释学习空间为何值得公共投入。", "交代运动设施的机会成本。"],
            ["引言明确支持的程度。", "比较公共学习空间对无安静住处学生的价值。", "说明使用率和不同社区需求如何影响取舍。"],
            "A shared study room can give learners a quiet place to work when their homes are crowded. However, that benefit justifies additional spending only where libraries are already full and existing sports facilities can meet demand."
        ),
        task(
            "school-skills", "学校课程的取舍", .discussion,
            "Some people believe secondary schools should devote more time to practical skills such as budgeting and cooking. Others believe schools should make more time for academic subjects.",
            "Discuss both views and give your own opinion.",
            ["分别展开两种观点。", "表明自己的判断。", "说明课程时间有限时如何取舍。"],
            ["实用技能减少从学校到独立生活的落差。", "学科知识能为之后的教育选择留下空间。", "比较将实用课程融入现有学科与单独排课的成本。"],
            "A budgeting project can make fractions and percentages easier to understand because students see them applied to rent and food. This approach gives practical skills a place in the timetable while retaining its academic purpose."
        ),
        task(
            "repair-and-replace", "维修与更换", .causes,
            "In many places, people replace small household appliances even when they could be repaired.",
            "Why does this happen, and what could businesses and local authorities do to encourage repair?",
            ["解释消费者选择更换的原因。", "分别讨论企业和地方机构可采取的措施。", "把措施和前文原因联系起来。"],
            ["从维修的等待时间和费用不确定性解释更换行为。", "提出配件供应与透明报价。", "说明共享维修点可以缓解的具体障碍。"],
            "A customer may buy a replacement when a repair requires two visits and the price is unknown. A fixed diagnostic fee and a written estimate could improve the decision by making the costs comparable in advance."
        ),
        task(
            "remote-work", "远程办公的利弊", .advantages,
            "An increasing number of organizations allow employees to work from home several days each week.",
            "Do the advantages of this change outweigh the disadvantages?",
            ["交代远程办公的利弊。", "提出比较标准并给出总体判断。", "举例说明哪些岗位或团队会受到影响。"],
            ["用通勤时间和招聘范围解释潜在好处。", "考虑新人辅导、协作和工作边界。", "按任务的独立程度比较利弊。"],
            "Working from home can make individual tasks easier to schedule, especially when a long commute previously divided the day. Yet a new employee may need regular in-person feedback, so the most useful arrangement can differ across stages of employment."
        ),
        task(
            "local-museums", "本地博物馆与年轻人", .twoQuestions,
            "Local museums often find it difficult to attract young adults who live nearby.",
            "Why might young adults visit infrequently? What could museums do to make their visits worthwhile?",
            ["给出一到两个具体原因。", "解释每个措施如何回应原因。", "说明怎样判断一次参观有价值。"],
            ["分析开放时间与青年日程是否匹配。", "用专题活动和互动方式讨论参观价值。", "提供衡量改进的具体迹象，如回访。"],
            "Later opening hours would help students and shift workers who cannot visit during the day. To encourage return visits, museums could pair those hours with a short workshop linked to one exhibit."
        ),
        task(
            "urban-travel", "城市通勤", .opinion,
            "Some city councils want to reserve more street space for buses, even if this makes driving less convenient.",
            "To what extent do you agree or disagree?",
            ["说明是否支持以及适用条件。", "解释道路空间调整如何改变通勤。", "回应依赖私家车的人可能遇到的困难。"],
            ["用每条车道可运送的人数作为比较基准。", "考虑可靠班次怎样影响乘客选择。", "说明在公交覆盖不足地区应怎样保护基本出行。"],
            "A bus lane is most useful when buses arrive often enough for adults to rely on them for work. If the local network has large gaps, the city could improve the routes before removing street space used by people who have few alternatives."
        ),
        task(
            "public-gardens", "城市社区花园", .discussion,
            "Some people want unused urban land to become community gardens. Others would prefer the same land to be used for housing.",
            "Discuss both views and give your own opinion.",
            ["说明社区花园和住房各自回应的需求。", "提出选址或分配空间的判断。", "明确自己倾向的做法。"],
            ["讨论共同使用的绿地能带来的公共价值。", "分析住房紧张时建设用地的价值。", "提出按地点选择用途或在住宅附近保留小块绿地。"],
            "A small garden can give neighbours a reason to meet regularly and can make a dense street more pleasant. In an area with severe overcrowding, however, a larger site near public transport may serve more residents if it is developed for housing."
        ),
        task(
            "digital-library", "数字图书馆", .advantages,
            "Some public libraries are replacing part of their printed collection with digital materials that readers can borrow remotely.",
            "Do the advantages of this change outweigh the disadvantages?",
            ["比较两种资源的可达性。", "讨论受影响的读者或材料类型。", "说明判断基于什么条件。"],
            ["分析远程借阅对难以到馆的人有什么帮助。", "考虑设备、网络及读屏障碍。", "解释保留关键纸质资源如何改变结果。"],
            "Remote borrowing helps people who cannot reach a library during opening hours. That benefit is strongest when the library also maintains printed copies of high-demand material for readers without reliable internet access."
        ),
        task(
            "food-waste", "家庭食物浪费", .causes,
            "Many households regularly throw away food that they bought but did not eat.",
            "What are the main reasons for this problem, and how could households and shops reduce the amount wasted?",
            ["具体说明浪费出现在哪些环节。", "覆盖家庭和商店的行动。", "解释措施怎样防止可食用食物被丢弃。"],
            ["从促销规格、采购计划与标签理解切入。", "比较小包装、按需补货与冷冻保存。", "在结论中把责任和可行措施分别落到家庭及商店。"],
            "Multi-buy offers can encourage shoppers to take more fresh food than they can use. A shop could offer the same price per unit in smaller quantities so that a one-person household can buy only what it needs."
        ),
        task(
            "volunteer-schools", "青年志愿服务", .twoQuestions,
            "Some schools encourage older students to take part in short community volunteering projects.",
            "What can students gain from such projects? How can schools make the projects accessible to students with different commitments?",
            ["说明一种可观察到的收获。", "解释具体参与障碍。", "给出学校可以实施的安排。"],
            ["讨论学生怎样练习与陌生人沟通。", "考虑照护责任、交通和课外工作。", "比较短期、本地和校内项目的可达性。"],
            "Students can learn how to explain a task to people outside their usual social group. Offering a choice between weekend and lunchtime projects would let students practise this skill even if they have commitments after school."
        )
    ] + ImportedLearningCatalog.writing

    private static func task(
        _ id: String, _ title: String, _ type: WritingQuestionType,
        _ situation: String, _ instruction: String, _ checklist: [String],
        _ outline: [String], _ paragraph: String
    ) -> WritingTask {
        WritingTask(
            id: id, version: 1, title: title, type: type, situation: situation, instruction: instruction,
            checkpoints: checklist, exampleOutline: outline, exampleParagraph: paragraph
        )
    }
}
