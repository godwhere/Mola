import XCTest

@MainActor
final class MolaFlowsTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testCompletesLessonAcrossRelaunchAndOpensPracticeAndHistory() throws {
        launch()
        tap(app.buttons["onboarding.save"])
        XCTAssertTrue(app.buttons["foundation.vocabulary"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["foundation.grammar"].exists)
        XCTAssertTrue(app.buttons["foundation.articles"].exists)
        capture("基础学习首页")

        openListeningPractice()
        for id in ["correction", "denial", "time", "paraphrase", "plural", "mixed"] {
            reveal(app.buttons["shortListening.lesson.\(id)"])
            XCTAssertTrue(app.buttons["shortListening.lesson.\(id)"].exists)
        }
        app.swipeDown()
        tap(app.buttons["shortListening.lesson.correction"])
        tap(app.buttons["lesson.advance"])
        let play = app.buttons["listening.playback"]
        tap(play)
        XCTAssertEqual(play.label, "暂停音频")
        choose("lecture-day", "Thursday")
        XCTAssertTrue(app.staticTexts["正确答案：Friday"].waitForExistence(timeout: 6))

        app.terminate()
        app.launch()
        openListeningPractice()
        tap(app.buttons["learn.startLesson"])
        XCTAssertTrue(app.staticTexts["正确答案：Friday"].waitForExistence(timeout: 6))
        capture("恢复已作答微课")
        tap(app.buttons["lesson.advance"])

        choose("lecture-signal", "moved to")
        tap(app.buttons["lesson.advance"])
        capture("短听力连续作答")
        choose("lecture-old-day", "Thursday")
        choose("lecture-confirmed", "Friday")
        tap(app.buttons["lesson.advance"])

        tap(app.buttons["listening.playback"])
        let meeting = app.buttons["answer.meeting-place.the café"]
        if meeting.waitForExistence(timeout: 2) {
            choose("meeting-place", "the café")
        } else {
            let transfer = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "lesson.checkAnswer.")).firstMatch
            XCTAssertTrue(transfer.exists, "需要显示独立检验题")
            let answer = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "answer.")).firstMatch
            tap(answer)
            tap(transfer)
        }
        tap(app.buttons["lesson.advance"])
        XCTAssertTrue(app.staticTexts["本次学习完成"].waitForExistence(timeout: 8))
        capture("微课完成")
        tap(app.buttons["lesson.favorites"])
        XCTAssertTrue(app.buttons["favorites.categories"].waitForExistence(timeout: 6))
        tap(app.navigationBars.buttons["BackButton"])

        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "去做相关测试")).firstMatch)
        XCTAssertTrue(app.staticTexts["校园活动安排"].waitForExistence(timeout: 6))
        tap(app.buttons["listening.start"])
        XCTAssertTrue(app.navigationBars["听力测试作答"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["显示本段原文"].exists)
        XCTAssertTrue(app.buttons["listening.playback"].isHittable)
        XCTAssertFalse(app.buttons["下一题"].exists)
        capture("专业听力")
        let pinnedY = app.buttons["listening.playback"].frame.midY
        tap(app.buttons["listening.playback"])
        tap(app.buttons["answer.workshop-studio.Studio Five"])
        enterAnswer("11", for: "workshop-time")
        let submit = app.buttons["listening.submit"]
        reveal(submit)
        XCTAssertEqual(app.buttons["listening.playback"].frame.midY, pinnedY, accuracy: 5)
        XCTAssertEqual(app.buttons["listening.questions"].value as? String, "已答 2 题，共 3 题")
        XCTAssertTrue(submit.wait(for: \.isEnabled, toEqual: true, timeout: 24))
        tap(submit)
        XCTAssertTrue(app.staticTexts["还有 1 题未作答。提交后将保留当前答案。"].waitForExistence(timeout: 6))
        tap(app.buttons["返回作答"])
        enterAnswer("camera", for: "workshop-bring")
        tap(submit)
        tap(app.buttons["test.confirmSubmit"])
        XCTAssertTrue(app.staticTexts["答对 2 / 3 题"].waitForExistence(timeout: 7))

        openFavorites()
        XCTAssertTrue(app.staticTexts["还没有收藏"].waitForExistence(timeout: 6))
        tap(app.navigationBars.buttons["BackButton"])
        tap(app.buttons["profile.history"])
        XCTAssertTrue(app.buttons["history.type"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "听懂改口后的信息")).firstMatch.exists)
    }

    func testDailyShowsThreeExercisesAndFavoritesOpenFromTheirTabs() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["tab.daily"])
        XCTAssertTrue(app.navigationBars["每日"].waitForExistence(timeout: 6))
        XCTAssertEqual(app.staticTexts["daily.progress"].label, "0/2")
        XCTAssertTrue(app.buttons["daily.vocabulary"].isHittable)
        XCTAssertTrue(app.buttons["daily.reading"].isHittable)
        XCTAssertTrue(app.buttons["daily.listening"].isHittable)
        XCTAssertFalse(app.tabBars.buttons["收藏"].exists)
        XCTAssertFalse(app.buttons["favorites.categories"].exists)
        XCTAssertFalse(app.buttons["profile.favorites"].exists)
        capture("每日学习计划")

        tap(app.buttons["tab.profile"])
        let saved = app.buttons["profile.favorites"]
        XCTAssertTrue(saved.waitForExistence(timeout: 6))
        XCTAssertTrue(saved.isHittable)
        capture("我的收藏入口")
        tap(saved)
        XCTAssertTrue(app.staticTexts["还没有收藏"].waitForExistence(timeout: 6))
        capture("我的收藏空状态")
        tap(app.navigationBars.buttons["BackButton"])
        XCTAssertTrue(saved.waitForExistence(timeout: 6))

        openListeningPractice()
        let shortcut = app.buttons["shortListening.favorites"]
        tap(shortcut)
        XCTAssertTrue(app.buttons["favorites.categories"].waitForExistence(timeout: 6))
        tap(app.navigationBars.buttons["BackButton"])
        XCTAssertTrue(shortcut.waitForExistence(timeout: 6))
    }

    func testDailyOpensEachExerciseAndCountsReadingFromFoundation() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["tab.daily"])
        let progress = app.staticTexts["daily.progress"]
        XCTAssertEqual(progress.label, "0/2")

        tap(app.buttons["daily.reading"])
        XCTAssertTrue(app.staticTexts["A Table for Everyone"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "articles.notes.p1").firstMatch.exists)
        tap(app.buttons["articles.mode.intensive"])
        tap(app.buttons["articles.lookup.words.p1"])
        tap(app.buttons["articles.lookup.word.table"])
        let queue = app.buttons["articles.lookup.queueWord"]
        tap(queue)
        XCTAssertEqual(queue.label, "已加入待学单词")
        XCTAssertFalse(queue.isEnabled)
        tap(app.buttons["articles.lookup.close"])
        tap(app.navigationBars.buttons["BackButton"])
        XCTAssertEqual(progress.label, "0/2")

        tap(app.buttons["daily.listening"])
        tap(app.buttons["lesson.advance"])
        let play = app.buttons["listening.playback"]
        tap(play)
        XCTAssertEqual(play.label, "暂停音频")
        tap(app.navigationBars.buttons["BackButton"])
        XCTAssertEqual(progress.label, "0/2")

        tap(app.buttons["daily.vocabulary"])
        tap(app.buttons["vocabulary.daily.recall"])
        XCTAssertTrue(app.buttons["vocabulary.daily.hint"].waitForExistence(timeout: 6))
        app.terminate()
        app.launch()
        let dailyTab = app.tabBars.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "tab.daily", "每日")).firstMatch
        tap(dailyTab)
        XCTAssertEqual(app.buttons["daily.vocabulary"].label, "继续学词")
        tap(app.buttons["daily.vocabulary"])
        XCTAssertTrue(app.buttons["vocabulary.daily.hint"].waitForExistence(timeout: 6))
        tap(app.navigationBars.buttons["BackButton"])

        let learningTab = app.tabBars.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "tab.learn", "基础学习")).firstMatch
        tap(learningTab)
        tap(app.buttons["foundation.articles"])
        tap(app.buttons["articles.item.article-twenty-minutes"])
        tap(app.buttons["articles.completeReading"])
        tap(app.navigationBars.buttons["BackButton"])
        tap(dailyTab)
        XCTAssertEqual(progress.label, "1/2")
        XCTAssertEqual(app.staticTexts["daily.status"].label, "今天已学")
        XCTAssertTrue(app.buttons["daily.reading"].label.contains("Twenty Minutes After Dinner"))
    }

    func testDailyListeningResultCanOpenWordCardsAndReturnToSamePlan() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["tab.daily"])
        tap(app.buttons["daily.listening"])
        tap(app.buttons["lesson.advance"])
        tap(app.buttons["listening.playback"])
        choose("lecture-day", "Friday")
        tap(app.buttons["lesson.advance"])
        choose("lecture-signal", "moved to")
        tap(app.buttons["lesson.advance"])
        choose("lecture-old-day", "Thursday")
        choose("lecture-confirmed", "Friday")
        tap(app.buttons["lesson.advance"])
        tap(app.buttons["listening.playback"])
        choose("meeting-place", "the café")
        tap(app.buttons["lesson.advance"])

        XCTAssertTrue(app.buttons["daily.finishForToday"].exists)
        tap(app.buttons["daily.continueToWords"])
        XCTAssertTrue(app.buttons["vocabulary.daily.recall"].waitForExistence(timeout: 6))
        tap(app.navigationBars.buttons["BackButton"])
        XCTAssertEqual(app.staticTexts["daily.progress"].label, "1/2")
        tap(app.buttons["daily.listening"])
        tap(app.buttons["daily.finishForToday"])
        XCTAssertEqual(app.staticTexts["daily.progress"].label, "1/2")
        tap(app.buttons["daily.vocabulary"])
        for _ in 0..<5 {
            tap(app.buttons["vocabulary.daily.recall"])
            tap(app.buttons["vocabulary.daily.hint"])
            tap(app.buttons["vocabulary.daily.rate.forgot"])
        }
        tap(app.buttons["返回每日"])
        XCTAssertEqual(app.staticTexts["daily.progress"].label, "2/2")
        XCTAssertEqual(app.staticTexts["daily.status"].label, "今日计划已完成")
        tap(app.buttons["daily.reading"])
        XCTAssertTrue(app.staticTexts["A Table for Everyone"].exists)
    }

    func testOpensSpeakingAndLocalDataFromIndependentTabs() {
        launch()
        capture("首次使用")
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["tab.professional"])
        XCTAssertTrue(app.staticTexts["专项测试"].waitForExistence(timeout: 7))
        for id in ["foundation.vocabulary", "foundation.grammar", "foundation.articles"] {
            XCTAssertFalse(app.buttons[id].exists)
        }
        capture("专业首页")
        for subject in ["reading", "listening", "writing", "speaking"] {
            XCTAssertTrue(app.buttons["tests.\(subject)"].exists)
        }
        tap(app.buttons["tests.speaking"])
        tap(app.buttons["Part 1"])
        tap(app.buttons["speakingTests.task.speaking-part1-weekends"])
        tap(app.buttons["speakingTests.start"])
        XCTAssertTrue(app.buttons["speaking.startRecording"].waitForExistence(timeout: 7))
        XCTAssertFalse(app.staticTexts["表达提示"].exists)
        capture("Part 1 口语题组")

        tap(app.buttons["tab.profile"])
        XCTAssertTrue(app.staticTexts["我的"].waitForExistence(timeout: 7))
        capture("我的学习")
        tap(app.buttons["profile.data"])
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "内容与个人数据")).firstMatch.waitForExistence(timeout: 7))
        capture("本机数据")
        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "我的资源库")).firstMatch)
        XCTAssertTrue(app.staticTexts["我的资源库"].waitForExistence(timeout: 7))
        capture("本机资源库")

        tap(app.navigationBars.buttons.firstMatch)
        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "导出个人学习备份")).firstMatch)
        let mediaScope = app.buttons["学习记录、导入原件和录音"]
        XCTAssertTrue(mediaScope.waitForExistence(timeout: 7))
        capture("备份导出范围")
    }

    func testCompletesVocabularyAndOpensShortSpeaking() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["tab.professional"])
        tap(app.buttons["tests.writing"])
        tap(app.buttons["writing.task.study-spaces"])
        tap(app.buttons["writing.start"])
        let essay = app.textViews["writing.essay"]
        tap(essay)
        essay.typeText("Public study rooms give local students a quiet place to work.")
        tap(app.buttons["writing.submit"])
        tap(app.buttons["test.confirmSubmit"])
        let vocabulary = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "练习词汇与表达")).firstMatch
        tap(vocabulary)
        XCTAssertTrue(app.buttons["vocabulary.daily.recall"].waitForExistence(timeout: 6))
        for index in 0..<5 {
            tap(app.buttons["vocabulary.daily.recall"])
            if index == 0 {
                app.terminate()
                app.launch()
                tap(app.buttons["tab.profile"])
                tap(app.buttons["profile.history"])
                tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "公共学习空间")).firstMatch)
                tap(vocabulary)
                XCTAssertTrue(app.buttons["vocabulary.daily.hint"].waitForExistence(timeout: 6))
                XCTAssertFalse(app.buttons["vocabulary.daily.recall"].exists)
            }
            tap(app.buttons["vocabulary.daily.hint"])
            let rating = app.buttons["vocabulary.daily.rate.forgot"]
            for _ in 0..<4 where !rating.exists { app.swipeUp() }
            if index == 0 { capture("单词回忆反馈") }
            tap(rating)
        }
        XCTAssertTrue(app.staticTexts["这一轮完成了"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["vocabulary.daily.next"].exists)
        capture("词汇完成")
        openSpeakingPractice()
        let shortTask = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "shortSpeaking.task.")).firstMatch
        tap(shortTask)
        XCTAssertTrue(app.buttons["speaking.startRecording"].waitForExistence(timeout: 6))
        capture("短口语题卡")
    }

    func testShowsBothAccentsAndKeepsStudyingWithoutDownloadedVocabularyAudio() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["foundation.vocabulary"])
        let search = vocabularySearchField
        tap(search)
        search.typeText("read\n")
        tap(app.buttons["foundation.vocabulary.word.read"])
        XCTAssertTrue(app.buttons["vocabulary.audio.british"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["vocabulary.audio.american"].exists)
        tap(app.buttons["vocabulary.definitions.expand"])
        let british = app.buttons["vocabulary.example.audio.british"]
        let american = app.buttons["vocabulary.example.audio.american"]
        XCTAssertTrue(american.exists)
        tap(british)
        XCTAssertTrue(app.staticTexts["这条用法或口音的音频尚未在本机找到，可以继续静默学习。"].waitForExistence(timeout: 6))
        tap(app.buttons["vocabulary.usage"])
        tap(app.buttons["过去式 / 过去分词"])
        XCTAssertTrue(app.staticTexts["I read the whole article yesterday."].waitForExistence(timeout: 6))
        let save = app.buttons["foundation.vocabulary.favoriteUsage"]
        tap(save)
        XCTAssertEqual(save.value as? String, "已收藏")
        capture("英美发音入口与离线查词")
    }

    func testCompletesCombinedListeningReview() {
        launch()
        tap(app.buttons["onboarding.save"])
        openListeningPractice()
        tap(app.buttons["shortListening.lesson.mixed"])
        tap(app.buttons["lesson.advance"])
        let player = app.buttons["listening.playback"]
        XCTAssertFalse(app.buttons["下一题"].exists)
        tap(player)
        XCTAssertTrue(player.wait(for: \.label, toEqual: "音频正在播放", timeout: 6))
        capture("综合复测连续作答")
        let pinnedY = player.frame.midY
        tap(app.buttons["answer.mixed-sale-day.Saturday"])
        tap(app.buttons["answer.mixed-locker-location.In the entrance lockers"])
        XCTAssertEqual(player.frame.midY, pinnedY, accuracy: 5)
        XCTAssertEqual(player.label, "音频正在播放")
        enterAnswer("10:40", for: "mixed-story-time")
        tap(app.buttons["answer.mixed-fee.Class materials"])
        enterAnswer("rulers", for: "mixed-table-supplies")
        XCTAssertEqual(app.buttons["listening.questions"].value as? String, "已答 5 题，共 5 题")
        tap(app.buttons["lesson.submitCombined"])
        XCTAssertTrue(app.staticTexts["本次学习完成"].waitForExistence(timeout: 6))
        capture("综合复测结果")
    }

    func testListeningWorksheetSharesInstructionsAndRestoresAnEditedQuestion() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["tab.professional"])
        tap(app.buttons["tests.listening"])
        tap(app.buttons["listening.test.br-ls-t1-p2"])
        tap(app.buttons["listening.start"])
        let first = app.textFields["answer.br-ls-t1-p2-q-11.text"]
        let second = app.textFields["answer.br-ls-t1-p2-q-12.text"]
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        let player = app.buttons["listening.playback"]
        let progress = app.buttons["listening.questions"]
        let pinnedY = player.frame.midY
        func assertHeaderIsReachable(file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(player.wait(for: \.isHittable, toEqual: true, timeout: 4), file: file, line: line)
            XCTAssertTrue(progress.wait(for: \.isHittable, toEqual: true, timeout: 4), file: file, line: line)
            XCTAssertEqual(player.frame.midY, pinnedY, accuracy: 5, file: file, line: line)
        }
        XCTAssertTrue(second.waitForExistence(timeout: 6))
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Complete the notes below.")).count, 1)
        XCTAssertTrue(first.label.hasPrefix("第 11 题"))
        XCTAssertFalse(app.buttons["下一题"].exists)
        capture("听力试卷原题号")
        enterAnswer("mill", for: "br-ls-t1-p2-q-11")
        assertHeaderIsReachable()
        tap(app.buttons["listening.questions"])
        tap(app.buttons["listening.jump.br-ls-t1-p2-q-12"])
        enterAnswer("bikes", for: "br-ls-t1-p2-q-12")
        assertHeaderIsReachable()
        capture("听力试卷多题滚动")
        tap(app.navigationBars.buttons["BackButton"])
        tap(app.buttons["listening.start"])
        XCTAssertTrue(second.waitForExistence(timeout: 6))
        XCTAssertEqual(second.value as? String, "bikes")
        tap(app.buttons["listening.questions"])
        tap(app.buttons["listening.jump.br-ls-t1-p2-q-11"])
        XCTAssertEqual(first.value as? String, "mill")
        assertHeaderIsReachable()

        tap(app.buttons["listening.questions"])
        tap(app.buttons["listening.jump.br-ls-t1-p2-q-16"])
        let match = app.buttons["answer.br-ls-t1-p2-q-16.match"]
        tap(match)
        tap(app.buttons["A · the learner pool"])
        XCTAssertEqual(match.value as? String, "A · the learner pool")
        XCTAssertEqual(app.buttons["listening.questions"].value as? String, "已答 3 题，共 10 题")
        XCTAssertTrue(app.buttons["answer.br-ls-t1-p2-q-17.match"].exists)
        assertHeaderIsReachable()
        capture("听力试卷匹配题")
    }

    func testAppTextSizeChangesAndPersistsAcrossRelaunch() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["tab.profile"])
        tap(app.buttons["profile.preferences"])
        let preview = app.staticTexts["preferences.textSize.preview"]
        let standard = preview.frame.height
        tap(app.buttons["较小"])
        XCTAssertLessThan(preview.frame.height, standard)
        let compact = preview.frame.height
        capture("全局字号较小")
        app.terminate()
        app.launch()
        tap(app.buttons["tab.profile"])
        tap(app.buttons["profile.preferences"])
        XCTAssertEqual(preview.frame.height, compact, accuracy: 1)
        tap(app.buttons["较大"])
        XCTAssertGreaterThan(preview.frame.height, standard)
        tap(app.buttons["跟随系统"])
        XCTAssertEqual(preview.frame.height, standard, accuracy: 1)
    }

    func testCatalogFiltersShowTheirSelectionsAndUpdateTheLists() {
        launch()
        tap(app.buttons["onboarding.save"])
        capture("新版基础学习首页")
        tap(app.buttons["foundation.grammar"])
        let level = app.buttons["建议难度"]
        tap(level)
        tap(app.buttons["基础 · A1–A2"])
        XCTAssertEqual(level.value as? String, "基础 · A1–A2")
        XCTAssertEqual(app.buttons["grammar.lesson.sentence-agreement"].label, "主语和动词要一致")
        tap(app.navigationBars.buttons["BackButton"])
        tap(app.buttons["foundation.articles"])
        let articleLevel = app.buttons["articles.filter.difficulty"]
        tap(articleLevel)
        tap(app.buttons["A2"])
        XCTAssertEqual(articleLevel.value as? String, "A2")
        XCTAssertTrue(app.buttons["articles.item.article-shared-table"].exists)
        tap(app.buttons["tab.professional"])
        capture("新版专业首页")
        tap(app.buttons["tests.reading"])
        let moreReading = app.buttons["reading.filters"]
        assertSameRow(app.buttons["reading.kind"], moreReading)
        capture("阅读题库工具栏")
        tap(moreReading)
        let count = app.buttons["题量"]
        tap(count)
        tap(app.buttons["4 题及以内"])
        XCTAssertEqual(count.value as? String, "4 题及以内")
        capture("阅读筛选字段")
        tap(app.buttons["查看题组"])
        XCTAssertEqual(moreReading.value as? String, "已选择 1 项")
        tap(app.navigationBars.buttons["BackButton"])

        tap(app.buttons["tests.listening"])
        let listeningType = app.buttons["listening.kind"]
        let moreListening = app.buttons["listening.filters"]
        assertSameRow(listeningType, moreListening)
        tap(listeningType)
        tap(app.buttons["填空"])
        XCTAssertEqual(listeningType.value as? String, "填空")
        capture("听力题库工具栏")
        tap(moreListening)
        tap(app.buttons["状态"])
        tap(app.buttons["已提交"])
        capture("听力筛选字段")
        tap(app.buttons["查看题组"])
        XCTAssertTrue(app.staticTexts["没有匹配的题组"].waitForExistence(timeout: 5))
        tap(app.buttons["清除筛选"])
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'listening.test.'")).firstMatch.exists)
        tap(app.navigationBars.buttons["BackButton"])

        tap(app.buttons["tests.writing"])
        let moreWriting = app.buttons["writing.filters"]
        assertSameRow(app.buttons["Task 1"], moreWriting)
        tap(app.buttons["Task 1"])
        tap(moreWriting)
        let type = app.buttons["题型"]
        tap(type)
        tap(app.buttons["柱状图"])
        XCTAssertEqual(type.value as? String, "柱状图")
        capture("写作筛选字段")
        tap(app.buttons["查看任务"])
        XCTAssertTrue(app.buttons["writing.task.br-wp-core-ac1-bar-transport-modes"].exists)
        XCTAssertEqual(moreWriting.value as? String, "已选择 1 项")
        capture("写作题库筛选")
        checkProfessionalSearch(fieldID: "writing.search", finishID: "writing.finishSearch", filter: moreWriting,
                                segment: app.buttons["Task 1"], query: "Verdon", missing: "没有匹配的任务",
                                resultID: "writing.task.br-wp-core-ac1-bar-transport-modes", captureName: "写作题干即时搜索")
        tap(app.navigationBars.buttons["BackButton"])

        tap(app.buttons["tests.speaking"])
        let moreSpeaking = app.buttons["speakingTests.filters"]
        assertSameRow(app.buttons["Part 3"], moreSpeaking)
        tap(app.buttons["Part 3"])
        capture("口语题库工具栏")
        tap(moreSpeaking)
        let status = app.buttons["完成状态"]
        tap(status)
        tap(app.buttons["未提交正式测试"])
        XCTAssertEqual(status.value as? String, "未提交正式测试")
        capture("口语筛选字段")
        tap(app.buttons["查看题目"])
        XCTAssertTrue(app.buttons["speakingTests.task.br-card-p3-festivals-change-801"].exists)
        XCTAssertEqual(moreSpeaking.value as? String, "已选择 1 项")
        checkProfessionalSearch(fieldID: "speakingTests.search", finishID: "speakingTests.finishSearch", filter: moreSpeaking,
                                segment: app.buttons["Part 3"], query: "traditional celebrations", missing: "没有符合条件的题目",
                                resultID: "speakingTests.task.br-card-p3-festivals-change-801", captureName: "口语提问即时搜索")

        tap(app.buttons["tab.profile"])
        capture("新版我的")
    }

    func testHistoryAndResourcesKeepScopeAndActionOnOneRow() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["tab.profile"])
        tap(app.buttons["profile.history"])
        let scope = app.buttons["history.type"]
        assertSameRow(app.buttons["本月"], scope)
        tap(app.buttons["本月"])
        tap(scope)
        tap(app.buttons["专项测试"])
        XCTAssertEqual(scope.value as? String, "专项测试")
        XCTAssertTrue(app.staticTexts["这段时间还没有学习记录"].exists)
        capture("学习记录范围与类型")
        tap(app.navigationBars.buttons["BackButton"])
        tap(app.buttons["profile.data"])
        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "我的资源库")).firstMatch)
        let add = app.buttons["resources.add"]
        assertSameRow(app.buttons["外部链接"], add)
        tap(app.buttons["课程资源"])
        XCTAssertTrue(app.staticTexts["内置听力材料"].waitForExistence(timeout: 5))
        tap(app.buttons["外部链接"])
        XCTAssertEqual(add.label, "收藏链接")
        capture("资源库类别与导入")
        tap(add)
        XCTAssertTrue(app.textFields["来源网址"].waitForExistence(timeout: 5))
    }

    private func assertSameRow(_ first: XCUIElement, _ second: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(first.waitForExistence(timeout: 6), file: file, line: line)
        XCTAssertTrue(second.waitForExistence(timeout: 6), file: file, line: line)
        XCTAssertEqual(first.frame.midY, second.frame.midY, accuracy: 8, file: file, line: line)
    }

    private func checkProfessionalSearch(fieldID: String, finishID: String, filter: XCUIElement, segment: XCUIElement,
                                         query: String, missing: String, resultID: String, captureName: String) {
        let field = app.searchFields[fieldID]
        assertSameRow(field, filter)
        XCTAssertLessThanOrEqual(segment.frame.maxX, filter.frame.minX)
        XCTAssertLessThanOrEqual(filter.frame.maxX, field.frame.minX)
        let compact = field.frame.width
        tap(field)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 6))
        XCTAssertFalse(filter.exists)
        XCTAssertFalse(segment.exists)
        XCTAssertGreaterThan(field.frame.width, compact + 60)
        field.typeText("zxq")
        XCTAssertTrue(app.staticTexts[missing].waitForExistence(timeout: 6))
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3) + query)
        XCTAssertTrue(app.buttons[resultID].waitForExistence(timeout: 6))
        captureDirectoryKeyboard(captureName, in: app)
        tap(app.buttons[finishID])
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertTrue(segment.isSelected)
        XCTAssertEqual(filter.value as? String, "已选择 1 项")
        XCTAssertEqual(field.value as? String, query)
        XCTAssertEqual(field.frame.width, compact, accuracy: 4)
    }

    func testChineseLookupOpensMultipleDictionarySenses() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["foundation.vocabulary"])
        let search = vocabularySearchField
        guard search.waitForExistence(timeout: 6) else {
            XCTFail("词典目录应提供可输入中文的搜索框。\n\(app.debugDescription)")
            return
        }
        tap(search)
        search.typeText("银行\n")
        let row = app.buttons["foundation.vocabulary.word.ecdict-ielts-bank"]
        reveal(row)
        XCTAssertTrue(row.label.contains("银行"))
        XCTAssertTrue(row.label.contains("动词"))
        capture("词表多词性简释")
        tap(row)
        let expand = app.buttons["vocabulary.definitions.expand"]
        XCTAssertTrue(expand.waitForExistence(timeout: 6))
        XCTAssertEqual(expand.value as? String, "已展开")
        XCTAssertEqual(app.staticTexts["vocabulary.gloss.名词"].label, "河岸；银行")
        XCTAssertTrue(app.staticTexts["vocabulary.gloss.动词"].label.contains("存入银行"))
        capture("bank 词性与简释")
        let senses = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH 'vocabulary.definitions.sense.'"))
        XCTAssertGreaterThan(senses.count, 3)
        XCTAssertTrue(senses.matching(NSPredicate(format: "label CONTAINS '银行'")).firstMatch.exists)
        XCTAssertTrue(senses.matching(NSPredicate(format: "label CONTAINS '河岸' OR label CONTAINS '河堤' OR label CONTAINS '河边'")).firstMatch.exists)
        tap(expand)
        XCTAssertEqual(expand.value as? String, "已收起")
        XCTAssertEqual(senses.count, 0)
        tap(expand)
        XCTAssertEqual(expand.value as? String, "已展开")
        reveal(senses.firstMatch)
        capture("bank 按词性查阅多义")
    }

    func testFoundationDirectoriesMoveTheCoverTitleIntoTheNavigationBar() {
        launch()
        tap(app.buttons["onboarding.save"])
        for (subject, title) in [("vocabulary", "单词表"), ("grammar", "语法"), ("articles", "文章")] {
            checkDirectoryCover(entry: "foundation.\(subject)", title: title)
        }
    }

    func testExamDirectoriesMoveTheCoverTitleIntoTheNavigationBar() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["tab.professional"])
        capture("新版专业首页")
        for (subject, title) in [("listening", "听力"), ("reading", "阅读"), ("writing", "写作"), ("speaking", "口语")] {
            let shortcut = ["listening", "speaking"].contains(subject) ? "\(subject).shortPractice" : nil
            checkDirectoryCover(entry: "tests.\(subject)", title: title, shortcut: shortcut)
        }
    }

    func testListeningAndReadingSearchKeepTheSelectedQuestionType() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["tab.professional"])
        for (subject, title, query) in [("listening", "听力", "校园活动"), ("reading", "阅读", "longer library")] {
            tap(app.buttons["tests.\(subject)"])
            let kind = app.buttons["\(subject).kind"]
            let filters = app.buttons["\(subject).filters"]
            let search = app.searchFields["\(subject).search"]
            XCTAssertTrue(search.waitForExistence(timeout: 6))
            assertSameRow(kind, filters)
            XCTAssertLessThan(filters.frame.maxX, search.frame.minX)
            tap(kind)
            tap(app.buttons["单选"])
            let originalWidth = search.frame.width
            tap(search)
            search.typeText(query)
            XCTAssertFalse(kind.exists || filters.exists)
            XCTAssertGreaterThan(search.frame.width, originalWidth + 60)
            XCTAssertTrue(app.navigationBars.staticTexts["1 个题组"].waitForExistence(timeout: 5))
            captureDirectoryKeyboard("目录\(title)搜索展开", in: app)
            tap(app.buttons["\(subject).finishSearch"])
            XCTAssertEqual(kind.value as? String, "单选")
            XCTAssertEqual(search.value as? String, query)
            tap(app.navigationBars.buttons["BackButton"])
        }
    }

    private func checkDirectoryCover(entry: String, title: String, shortcut: String? = nil) {
        tap(app.buttons[entry])
        let heading = app.staticTexts["foundation.directory.cover"]
        let pinned = app.navigationBars.staticTexts[title]
        XCTAssertTrue(heading.waitForExistence(timeout: 8))
        XCTAssertEqual(heading.label, title)
        XCTAssertFalse(pinned.exists)
        XCTAssertTrue(app.navigationBars.buttons["BackButton"].isHittable)
        if let shortcut { XCTAssertTrue(app.buttons[shortcut].isHittable) }
        capture("\(title)目录头图")
        app.swipeUp(velocity: .slow)
        XCTAssertTrue(pinned.waitForExistence(timeout: 4))
        XCTAssertFalse(heading.exists)
        if let shortcut { XCTAssertTrue(app.buttons[shortcut].isHittable) }
        capture("\(title)目录滚动标题")
        app.swipeDown()
        XCTAssertTrue(heading.waitForExistence(timeout: 4))
        XCTAssertFalse(pinned.exists)
        tap(app.navigationBars.buttons["BackButton"])
    }

    func testWordDirectorySearchExpandsAndRestoresBothFilterRows() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["foundation.vocabulary"])

        let search = vocabularySearchField
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        let word = app.buttons["单词"]
        let phrase = app.buttons["短语"]
        let book = app.buttons["foundation.vocabulary.book"]
        let favorites = app.buttons["foundation.vocabulary.favorites"]
        let batchSave = app.buttons["foundation.vocabulary.addSelection"]
        XCTAssertFalse(app.buttons["foundation.vocabulary.daily"].exists)
        XCTAssertFalse(app.buttons["词汇练习"].exists)
        XCTAssertFalse(batchSave.exists)
        XCTAssertTrue(word.isHittable && phrase.isHittable && book.isHittable && favorites.isHittable)
        XCTAssertEqual(word.frame.midY, search.frame.midY, accuracy: 3)
        XCTAssertEqual(book.frame.midY, favorites.frame.midY, accuracy: 3)
        XCTAssertLessThan(phrase.frame.maxX, search.frame.minX + 1)
        XCTAssertLessThan(book.frame.maxX, favorites.frame.minX)
        let compactWidth = search.frame.width
        capture("目录词表默认")

        tap(search)
        let keyboardVisible = NSPredicate { [self] _, _ in
            app.keyboards.allElementsBoundByIndex.contains { $0.frame.intersection(app.frame).height > 120 }
        }
        let appears = XCTNSPredicateExpectation(predicate: keyboardVisible, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [appears], timeout: 8), .completed)
        XCTAssertFalse(phrase.exists)
        XCTAssertFalse(book.exists)
        XCTAssertGreaterThan(search.frame.width, compactWidth + 70)
        search.typeText("read")
        XCTAssertTrue(app.buttons["foundation.vocabulary.word.read"].waitForExistence(timeout: 6))
        XCTAssertTrue(keyboardVisible.evaluate(with: app))
        capture("目录词表搜索展开")

        tap(app.buttons["foundation.vocabulary.finishSearch"])
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertTrue(phrase.isHittable && book.isHittable && favorites.isHittable)
        XCTAssertEqual(search.frame.width, compactWidth, accuracy: 3)
        XCTAssertEqual(search.value as? String, "read")
        tap(book)
        tap(app.buttons["雅思基础 · 25 个示例用法"])
        XCTAssertEqual(book.value as? String, "雅思基础 · 25 个示例用法")
        XCTAssertEqual(book.frame.midY, favorites.frame.midY, accuracy: 3)
        tap(app.buttons["foundation.vocabulary.select"])
        XCTAssertTrue(batchSave.isHittable)
        tap(app.buttons["foundation.vocabulary.select"])
        XCTAssertFalse(batchSave.exists)
    }

    func testFoundationVocabularyBrowsesWordbooksAndOpensSearchedEntry() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["foundation.vocabulary"])
        XCTAssertTrue(app.staticTexts["foundation.directory.cover"].waitForExistence(timeout: 6))
        capture("基础学习单词表")

        tap(app.buttons["foundation.vocabulary.book"])
        tap(app.buttons["雅思基础 · 25 个示例用法"])
        XCTAssertEqual(app.buttons["foundation.vocabulary.book"].value as? String, "雅思基础 · 25 个示例用法")
        let search = vocabularySearchField
        tap(search)
        search.typeText("READ")
        XCTAssertFalse(app.buttons["foundation.vocabulary.daily"].exists)
        tap(app.buttons["foundation.vocabulary.word.read"])
        XCTAssertTrue(app.staticTexts["阅读；读懂文字"].waitForExistence(timeout: 6))
        let british = app.buttons["vocabulary.audio.british"]
        let american = app.buttons["vocabulary.audio.american"]
        XCTAssertTrue(british.exists && american.exists)
        XCTAssertEqual(british.frame.midY, american.frame.midY, accuracy: 2)
        tap(app.buttons["vocabulary.definitions.expand"])
        let usageSelector = app.buttons["vocabulary.usage"]
        tap(usageSelector)
        tap(app.buttons["过去式 / 过去分词"])
        XCTAssertTrue(app.staticTexts["I read the whole article yesterday."].waitForExistence(timeout: 6))
        XCTAssertEqual(usageSelector.value as? String, "过去式 / 过去分词")
        XCTAssertGreaterThanOrEqual(usageSelector.frame.width, min(app.frame.width, 570) * 0.72)
        XCTAssertGreaterThanOrEqual(usageSelector.frame.height, 44)
        capture("单词表读音及例句")
        tap(app.navigationBars.buttons["BackButton"])
        XCTAssertTrue(app.staticTexts["foundation.directory.cover"].waitForExistence(timeout: 6))
        XCTAssertEqual(app.buttons["foundation.vocabulary.book"].value as? String, "雅思基础 · 25 个示例用法")
    }

    func testFoundationVocabularyAlphabetAndFavoritesInSeparateLists() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["foundation.vocabulary"])

        let letterZ = app.buttons["foundation.vocabulary.alphabet.Z"]
        XCTAssertFalse(letterZ.exists)
        let rows = app.scrollViews["foundation.vocabulary.rows"]
        let drag = rows.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
        drag.press(forDuration: 0.03, thenDragTo: rows.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.14)))
        XCTAssertTrue(letterZ.waitForExistence(timeout: 3))
        letterZ.tap()
        let endSection = app.staticTexts["foundation.vocabulary.section.Z"]
        XCTAssertTrue(endSection.waitForExistence(timeout: 4))
        XCTAssertTrue(endSection.isHittable)
        capture("单词表字母快选")
        let hides = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: letterZ)
        XCTAssertEqual(XCTWaiter.wait(for: [hides], timeout: 5), .completed)

        let header = app.buttons["foundation.vocabulary.showHeader"]
        XCTAssertTrue(header.waitForExistence(timeout: 4))
        let zone = app.buttons["foundation.vocabulary.word.br-vocab-ox-zone"]
        XCTAssertTrue(zone.isHittable)
        let originalY = zone.frame.midY
        tap(zone)
        XCTAssertTrue(app.buttons["foundation.vocabulary.favoriteEntry"].waitForExistence(timeout: 6))
        tap(app.navigationBars.buttons["BackButton"])
        let returns = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: zone)
        XCTAssertEqual(XCTWaiter.wait(for: [returns], timeout: 6), .completed)
        XCTAssertEqual(zone.frame.midY, originalY, accuracy: zone.frame.height + 3)
        capture("单词表收起表头")
        XCTAssertFalse(app.buttons["foundation.vocabulary.daily"].exists)
        XCTAssertFalse(app.buttons["foundation.vocabulary.addSelection"].exists)
        tap(header)
        XCTAssertTrue(app.buttons["foundation.vocabulary.book"].isHittable)

        let search = vocabularySearchField
        tap(search)
        search.typeText("vehicle")
        let word = app.buttons["foundation.vocabulary.word.br-vocab-ox-vehicle"]
        let phrase = app.buttons["foundation.vocabulary.word.br-trn-electric-vehicle"]
        let bookmark = app.buttons["foundation.vocabulary.favoriteEntry"]
        let back = app.navigationBars.buttons["BackButton"]
        XCTAssertTrue(word.waitForExistence(timeout: 6))
        XCTAssertFalse(phrase.exists)
        XCTAssertFalse(app.buttons["foundation.vocabulary.favorite.br-vocab-ox-vehicle"].exists)
        tap(word)
        tap(bookmark)
        XCTAssertEqual(bookmark.value as? String, "已收藏")
        tap(back)

        tap(app.buttons["短语"])
        XCTAssertTrue(phrase.waitForExistence(timeout: 6))
        XCTAssertFalse(word.exists)
        XCTAssertFalse(app.buttons["foundation.vocabulary.favorite.br-trn-electric-vehicle"].exists)
        tap(phrase)
        tap(bookmark)
        XCTAssertEqual(bookmark.value as? String, "已收藏")
        tap(back)
        tap(app.buttons["foundation.vocabulary.favorites"])
        tap(phrase)
        XCTAssertEqual(bookmark.value as? String, "已收藏")
        tap(bookmark)
        tap(back)
        XCTAssertTrue(app.descendants(matching: .any)["foundation.vocabulary.empty"].firstMatch.waitForExistence(timeout: 6))
        tap(app.buttons["单词"])
        XCTAssertTrue(word.waitForExistence(timeout: 6))
    }

    func testVocabularyListFitsLongWordsOnOneLine() {
        launch(extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"])
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["foundation.vocabulary"])
        let search = vocabularySearchField
        tap(search)
        search.typeText("administrat")
        tap(app.buttons["foundation.vocabulary.finishSearch"])

        for id in ["br-vocab-ox-administration", "ecdict-ielts-administrator"] {
            let row = app.buttons["foundation.vocabulary.word.\(id)"]
            XCTAssertTrue(row.waitForExistence(timeout: 6))
            XCTAssertLessThanOrEqual(row.frame.height, 70)
        }
        capture("单词表长单词")
    }

    func testVocabularyListFitsLongPhrasesWithoutIPA() {
        launch(extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"])
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["foundation.vocabulary"])
        tap(app.buttons["短语"])
        let search = vocabularySearchField
        tap(search)
        search.typeText("the evidence suggests")
        tap(app.buttons["foundation.vocabulary.finishSearch"])
        let row = app.buttons["foundation.vocabulary.word.br-fw-the-evidence-suggests-though-it-does-not-prove"]
        reveal(row)
        XCTAssertTrue(row.label.contains("the evidence suggests though it does not prove"))
        XCTAssertFalse(row.label.contains("/"))
        XCTAssertLessThanOrEqual(row.frame.height, 70)
        capture("单词表长短语")
        tap(row)
        for accent in ["british", "american"] {
            let audio = app.buttons["vocabulary.audio.\(accent)"]
            XCTAssertTrue(audio.waitForExistence(timeout: 6))
            XCTAssertFalse(audio.label.contains("/"))
        }
    }

    func testVocabularySelectionBookmarksBothWordSenses() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["foundation.vocabulary"])
        tap(app.buttons["foundation.vocabulary.book"])
        tap(app.buttons["雅思基础 · 25 个示例用法"])
        tap(app.buttons["foundation.vocabulary.select"])
        let search = vocabularySearchField
        tap(search)
        search.typeText("record\n")

        let add = app.buttons["foundation.vocabulary.addSelection"]
        XCTAssertFalse(add.isEnabled)
        let noun = app.buttons["foundation.vocabulary.word.record-noun"]
        let verb = app.buttons["foundation.vocabulary.word.record-verb"]
        tap(noun)
        tap(verb)
        let selected = NSPredicate(format: "selected == true")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: selected, object: noun),
                                          XCTNSPredicateExpectation(predicate: selected, object: verb)], timeout: 6), .completed)
        XCTAssertTrue(add.label.contains("2"))
        capture("词表选择与批量收藏")
        tap(add)
        XCTAssertTrue(app.staticTexts["foundation.vocabulary.favoriteNotice"].waitForExistence(timeout: 6))

        tap(app.buttons["foundation.vocabulary.word.record-verb"])
        let saved = app.buttons["foundation.vocabulary.favoriteEntry"]
        XCTAssertEqual(saved.value as? String, "已收藏")
        openFavorites()
        XCTAssertTrue(app.staticTexts["2 项已收藏"].waitForExistence(timeout: 6))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'favorites.item.'")).count, 2)
    }

    func testFoundationVocabularyShowsSourcesAndFollowsFormAndPhraseLinks() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["foundation.vocabulary"])

        let search = vocabularySearchField
        tap(search)
        search.typeText("vehicle")
        tap(app.buttons["foundation.vocabulary.word.br-vocab-ox-vehicle"])
        XCTAssertTrue(app.staticTexts["更多例句"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["广场内禁止车辆通行。"].exists)
        XCTAssertFalse(app.staticTexts["单词详情"].exists)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "点击试听")).firstMatch.exists)
        capture("英中例句")
        tap(app.buttons["释义补充与来源"])
        XCTAssertTrue(app.staticTexts["Open English WordNet 2025"].firstMatch.exists)
        XCTAssertFalse(app.links["Open English WordNet 2025"].exists)
        for text in ["CC0-1.0", "eSpeak NG", "例句中的用法", "用法与语境"] {
            XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch.exists)
        }
        capture("词条补充释义")
        tap(app.buttons["释义补充与来源"])
        let phrase = app.buttons["foundation.vocabulary.related.br-trn-electric-vehicle"]
        let form = app.buttons["foundation.vocabulary.form.复数:vehicles"]
        for _ in 0..<4 where !phrase.isHittable { app.swipeUp() }
        XCTAssertLessThan(form.frame.minY, phrase.frame.minY)
        XCTAssertTrue(app.staticTexts["相关词组/短语"].exists)
        capture("相关词形与词组")
        tap(phrase)
        XCTAssertTrue(app.staticTexts["electric vehicle"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["电动汽车"].exists)
        tap(app.navigationBars.buttons["BackButton"])
        tap(form)
        XCTAssertTrue(app.staticTexts["词形详情"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["vehicles"].exists)
        capture("Page-12")
    }

    func testFoundationVocabularySwipesBetweenEntriesAndKeepsEdgeBack() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["foundation.vocabulary"])
        tap(app.buttons["foundation.vocabulary.book"])
        tap(app.buttons["雅思基础 · 25 个示例用法"])
        let search = vocabularySearchField
        tap(search)
        search.typeText("record")
        XCTAssertTrue(app.staticTexts["2 个词条"].waitForExistence(timeout: 6))
        tap(app.buttons["foundation.vocabulary.word.record-noun"])
        let menu = app.buttons["foundation.vocabulary.meaning"]
        func expectPart(_ part: String, line: UInt = #line) {
            let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value BEGINSWITH %@", part), object: menu)
            XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 6), .completed, line: line)
        }
        expectPart("名词")
        XCTAssertFalse(app.buttons["foundation.vocabulary.previous"].exists)
        XCTAssertFalse(app.buttons["foundation.vocabulary.next"].exists)
        XCTAssertFalse(app.staticTexts["单词详情"].exists)
        let lower = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.72))
        let upper = app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.34))
        lower.press(forDuration: 0.05, thenDragTo: upper)
        expectPart("名词")
        let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.42))
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.42))
        left.press(forDuration: 0.05, thenDragTo: right)
        expectPart("名词")
        right.press(forDuration: 0.05, thenDragTo: left)
        expectPart("动词")
        right.press(forDuration: 0.05, thenDragTo: left)
        expectPart("动词")
        left.press(forDuration: 0.05, thenDragTo: right)
        expectPart("名词")
        right.press(forDuration: 0.05, thenDragTo: left)
        expectPart("动词")
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.42))
        edge.press(forDuration: 0.05, thenDragTo: right)
        XCTAssertTrue(app.buttons["foundation.vocabulary.word.record-noun"].waitForExistence(timeout: 6))
        XCTAssertEqual(vocabularySearchField.value as? String, "record")
    }

    func testGrammarReopensFromDirectoryAndReviewsTheSameLesson() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["foundation.grammar"])
        tap(app.buttons["grammar.lesson.sentence-agreement"])
        XCTAssertTrue(app.buttons["grammar.start"].waitForExistence(timeout: 6))
        capture("语法课程讲解")
        tap(app.buttons["grammar.start"])
        tap(app.buttons["grammar.hint"])
        tap(app.buttons["grammar.option.option-0"])
        tap(app.buttons["grammar.check"])
        XCTAssertTrue(app.descendants(matching: .any)["grammar.feedback"].firstMatch.exists)
        app.terminate()
        app.launch()
        tap(app.buttons["foundation.grammar"])
        tap(app.buttons["grammar.lesson.sentence-agreement"])
        XCTAssertTrue(app.descendants(matching: .any)["grammar.feedback"].firstMatch.waitForExistence(timeout: 6))
        tap(app.buttons["grammar.next"])
        for _ in 0..<2 {
            tap(app.buttons["grammar.option.option-0"])
            tap(app.buttons["grammar.check"])
            tap(app.buttons["grammar.next"])
        }
        tap(app.buttons["grammar.finish"])
        XCTAssertTrue(app.staticTexts["可在本课重练错题和使用过提示的题目。"].waitForExistence(timeout: 6))
        capture("语法课程结果")
        tap(app.navigationBars.buttons["BackButton"])
        let lesson = app.buttons["grammar.lesson.sentence-agreement"]
        XCTAssertTrue(lesson.waitForExistence(timeout: 6))
        XCTAssertEqual(lesson.label, "主语和动词要一致")
        capture("基础语法目录与共享进度")
        tap(lesson)
        XCTAssertTrue(app.buttons["grammar.start"].waitForExistence(timeout: 6))
        tap(app.buttons["grammar.lesson.mistakes"])
        XCTAssertTrue(app.staticTexts["grammar.question"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.descendants(matching: .any)["grammar.feedback"].firstMatch.exists)
        openFavorites()
        XCTAssertTrue(app.staticTexts["还没有收藏"].waitForExistence(timeout: 6))
    }

    func testArticleNarrationPlaysWholeAndCurrentParagraphInBothAccents() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["foundation.articles"])
        tap(app.buttons["articles.item.article-shared-table"])
        tap(app.buttons["articles.mode.intensive"])

        let status = app.staticTexts["articles.narration.status"]
        func expectPlayback(_ phase: String, accent: String, scope: String,
                            file: StaticString = #filePath, line: UInt = #line) {
            let predicate = NSPredicate(format: "value == %@", "\(phase):\(accent):article-shared-table:\(scope)")
            let expectation = XCTNSPredicateExpectation(predicate: predicate, object: status)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 6), .completed, file: file, line: line)
        }

        tap(app.buttons["articles.narration.accent.british"])
        tap(app.buttons["articles.narration.full"])
        expectPlayback("playing", accent: "british", scope: "full")
        tap(app.buttons["articles.narration.pauseResume"])
        expectPlayback("paused", accent: "british", scope: "full")
        tap(app.buttons["articles.narration.pauseResume"])
        expectPlayback("playing", accent: "british", scope: "full")
        tap(app.buttons["articles.narration.accent.american"])
        XCTAssertFalse(app.buttons["articles.narration.pauseResume"].exists)
        tap(app.buttons["articles.narration.full"])
        expectPlayback("playing", accent: "american", scope: "full")
        tap(app.buttons["articles.narration.paragraph"])
        expectPlayback("playing", accent: "american", scope: "p1")
        tap(app.buttons["articles.narration.stop"])
        XCTAssertFalse(app.buttons["articles.narration.pauseResume"].exists)
        tap(app.buttons["articles.narration.accent.british"])
        tap(app.buttons["articles.narration.paragraph"])
        expectPlayback("playing", accent: "british", scope: "p1")
        tap(app.buttons["下一段"])
        XCTAssertFalse(app.buttons["articles.narration.pauseResume"].exists)
        tap(app.buttons["articles.narration.paragraph"])
        expectPlayback("playing", accent: "british", scope: "p2")
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertFalse(app.buttons["articles.narration.pauseResume"].exists)
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.buttons["articles.item.article-shared-table"])
        tap(app.buttons["articles.mode.intensive"])
        XCTAssertTrue(app.staticTexts["articles.readingPosition"].label.hasPrefix("第 2 /"))
        XCTAssertFalse(app.buttons["articles.narration.pauseResume"].exists)
        capture("文章英美整篇与分段示范")
    }

    func testArticleReadingRestoresPositionAndDeniedRecordingKeepsReading() {
        app.resetAuthorizationStatus(for: .microphone)
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["foundation.articles"])
        tap(app.buttons["articles.item.article-shared-table"])
        tap(app.buttons["articles.mode.intensive"])
        XCTAssertTrue(app.staticTexts["articles.readingPosition"].waitForExistence(timeout: 6))
        let originalPosition = app.staticTexts["articles.readingPosition"].label
        tap(app.buttons["articles.lookup.words.p1"])
        tap(app.buttons["articles.lookup.word.table"])
        let bookmark = app.buttons["foundation.vocabulary.favoriteEntry"]
        tap(bookmark)
        XCTAssertEqual(bookmark.value as? String, "已收藏")
        tap(app.buttons["articles.lookup.close"])
        XCTAssertEqual(app.staticTexts["articles.readingPosition"].label, originalPosition)
        capture("文章分段阅读")
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.buttons["articles.item.article-shared-table"])
        tap(app.buttons["articles.mode.intensive"])
        tap(app.buttons["下一段"])
        XCTAssertTrue(app.staticTexts["articles.readingPosition"].label.hasPrefix("第 2 /"))
        app.terminate()
        app.launch()
        tap(app.buttons["foundation.articles"])
        tap(app.buttons["articles.item.article-shared-table"])
        tap(app.buttons["articles.mode.intensive"])
        XCTAssertTrue(app.staticTexts["articles.readingPosition"].label.hasPrefix("第 2 /"))
        for _ in 0..<7 {
            if !app.buttons["下一段"].isEnabled { break }
            tap(app.buttons["下一段"])
        }
        tap(app.buttons["articles.completeReading"])
        XCTAssertTrue(app.staticTexts["阅读已完成"].waitForExistence(timeout: 6))
        capture("文章阅读完成")
        for _ in 0..<4 { app.swipeDown() }
        tap(app.buttons["articles.mode.aloud"])
        XCTAssertTrue(app.buttons["articles.startAloud"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.staticTexts["全文朗读已完成"].exists)
        capture("文章朗读入口")
        tap(app.buttons["articles.narration.full"])
        XCTAssertTrue(app.buttons["articles.narration.pauseResume"].waitForExistence(timeout: 6))
        tap(app.buttons["articles.startAloud"])
        let prompt = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if prompt.waitForExistence(timeout: 5) {
            tap(prompt.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow", "不允许"])).firstMatch)
        }
        XCTAssertTrue(app.staticTexts["请在系统设置允许「雅思魔啦」使用麦克风，再开始录音。"].waitForExistence(timeout: 7))
        XCTAssertFalse(app.staticTexts["全文朗读已完成"].exists)
        XCTAssertFalse(app.buttons["articles.narration.pauseResume"].exists)
        tap(app.buttons["articles.mode.intensive"])
        XCTAssertTrue(app.staticTexts["articles.readingPosition"].waitForExistence(timeout: 6))
        tap(app.navigationBars.buttons["BackButton"])
        XCTAssertTrue(app.buttons["articles.item.article-shared-table"].waitForExistence(timeout: 6))
    }

    func testArticleContinuousReaderLooksUpWordsAndRestoresPositionAndType() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["foundation.articles"])
        tap(app.buttons["articles.item.article-shared-table"])
        let position = app.staticTexts["articles.reader.position"]
        XCTAssertTrue(position.waitForExistence(timeout: 6))
        XCTAssertTrue(position.label.hasPrefix("第 1 /"))
        let tab = app.buttons["tab.daily"]
        XCTAssertFalse(tab.exists && tab.isHittable)
        let font = app.buttons["articles.reader.font"]
        tap(font)
        tap(app.buttons["articles.reader.size.standard"])
        capture("文章连续阅读")
        let firstParagraph = app.descendants(matching: .any).matching(identifier: "articles.reader.paragraph.p1").firstMatch
        XCTAssertTrue(firstParagraph.waitForExistence(timeout: 6))
        firstParagraph.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.045)).tap()
        let close = app.buttons["articles.lookup.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        tap(close)
        XCTAssertTrue(position.label.hasPrefix("第 1 /"))
        tap(font)
        tap(app.buttons["articles.reader.size.extraLarge"])
        XCTAssertTrue(font.label.contains("大字号"))
        let scroll = app.scrollViews["articles.reader.scroll"]
        for _ in 0..<4 where position.label.hasPrefix("第 1 /") { scroll.swipeUp() }
        let savedPosition = position.label
        XCTAssertFalse(savedPosition.hasPrefix("第 1 /"))
        XCTAssertFalse(app.staticTexts["阅读已完成"].exists)
        app.terminate()
        app.launch()
        tap(app.buttons["foundation.articles"])
        tap(app.buttons["articles.item.article-shared-table"])
        XCTAssertTrue(position.waitForExistence(timeout: 6))
        XCTAssertEqual(position.label, savedPosition)
        let number = savedPosition.split(separator: " ")[1]
        let restored = app.descendants(matching: .any).matching(identifier: "articles.reader.paragraph.p" + number).firstMatch
        XCTAssertTrue(restored.isHittable)
        XCTAssertLessThan(restored.frame.minY, scroll.frame.maxY - 60)
        XCTAssertTrue(font.label.contains("大字号"))
        tap(app.buttons["articles.mode.intensive"])
        XCTAssertEqual(app.staticTexts["articles.readingPosition"].label, savedPosition)
        tap(app.buttons["articles.mode.reading"])
        tap(font)
        tap(app.buttons["articles.reader.size.standard"])
        tap(app.navigationBars.buttons["BackButton"])
        XCTAssertTrue(tab.waitForExistence(timeout: 5) && tab.isHittable)
    }

    func testDecliningMicrophoneKeepsOtherLearningAvailable() {
        app.resetAuthorizationStatus(for: .microphone)
        launch()
        tap(app.buttons["onboarding.save"])
        openSpeakingPractice()
        tap(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "shortSpeaking.task.")).firstMatch)
        tap(app.buttons["speaking.startRecording"])
        let systemPrompt = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if systemPrompt.waitForExistence(timeout: 5) {
            let deny = systemPrompt.buttons.matching(NSPredicate(
                format: "label IN %@", ["Don’t Allow", "Don't Allow", "不允许"]
            )).firstMatch
            tap(deny)
        }
        XCTAssertTrue(app.staticTexts["请在系统设置允许「雅思魔啦」使用麦克风，再开始录音。"].waitForExistence(timeout: 7))
        XCTAssertFalse(app.buttons["speaking.submitRecording"].exists)
        tap(app.buttons["tab.learn"])
        XCTAssertTrue(app.buttons["foundation.vocabulary"].waitForExistence(timeout: 6))
    }

    func testReadingWorksheetUsesOriginalNumbersAndMatchingOptions() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["tab.professional"])
        tap(app.buttons["tests.reading"])
        tap(app.buttons["reading.kind"])
        tap(app.buttons["标题匹配"])
        let task = app.buttons["reading.set.br-rp-a2"]
        reveal(task)
        XCTAssertFalse(task.label.contains("BandReady"))
        tap(task)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'BandReady'")).firstMatch.exists)
        tap(app.buttons["reading.begin"])
        XCTAssertTrue(app.buttons["reading.mark"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["段落 A"].exists)
        capture("阅读匹配题原文")
        tap(app.buttons["reading.panel.questions"])
        let heading = app.buttons["reading.answer.br-rp-a2-q-14"]
        tap(heading)
        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Rules written for a different machine")).firstMatch)
        let selected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@", "different machine"), object: heading
        )
        let response = XCTWaiter.wait(for: [selected], timeout: 4)
        capture("阅读标题匹配")
        XCTAssertEqual(response, .completed, "选项回显 \(heading.label) \(heading.value ?? "")")
        tap(app.buttons["reading.progress"])
        tap(app.buttons["第 22 题 · 未答"])
        let gap = app.textFields["reading.answer.br-rp-a2-q-22"]
        XCTAssertTrue(gap.waitForExistence(timeout: 5) && gap.isHittable)
        tap(gap)
        gap.typeText("sites\n")
        tap(app.buttons["reading.progress"])
        tap(app.buttons["第 14 题 · 已答"])
        let returned = heading.waitForExistence(timeout: 5) && heading.isHittable
        capture("阅读远距离跳题")
        XCTAssertTrue(returned)
        XCTAssertTrue((heading.value as? String)?.contains("different machine") == true)
    }

    func testContinuousReadingKeepsAnswersAndPositionAcrossPanelsAndRelaunch() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["tab.professional"])
        tap(app.buttons["tests.reading"])
        tap(app.buttons["reading.set.library-evenings"])
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "自编教学材料")).firstMatch.exists)
        tap(app.buttons["reading.begin"])
        XCTAssertTrue(app.buttons["reading.mark"].waitForExistence(timeout: 5))
        capture("阅读连续原文")
        XCTAssertFalse(app.staticTexts["第 1 段"].exists)
        tap(app.buttons["reading.mark"])
        let marker = app.descendants(matching: .any).matching(identifier: "reading.marker.search").firstMatch
        tap(marker)
        marker.typeText("trial\n")
        let match = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'trial'")).firstMatch
        tap(match)
        XCTAssertTrue(match.isSelected)
        XCTAssertTrue(app.buttons["完成"].firstMatch.waitForExistence(timeout: 2))
        capture("阅读全文标记")
        tap(app.buttons["完成"].firstMatch)
        XCTAssertTrue(app.buttons["reading.panel.questions"].waitForExistence(timeout: 5))
        capture("阅读已标记词句")
        tap(app.buttons["reading.panel.questions"])
        let first = app.buttons["reading.answer.library-evenings-q1.false"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        capture("阅读连续首题")
        tap(first)
        XCTAssertFalse(app.buttons["下一题"].exists)
        tap(app.buttons["reading.answer.library-evenings-q2.choice-2"])
        let field = app.textFields["reading.answer.library-evenings-q3"]
        tap(field)
        field.typeText("self-service machines\n")
        let last = app.buttons["reading.answer.library-evenings-q5.not-given"]
        tap(last)
        XCTAssertTrue(last.isSelected)
        capture("阅读连续答题")
        tap(app.buttons["reading.panel.passage"])
        tap(app.buttons["reading.panel.questions"])
        XCTAssertTrue(last.isHittable && last.isSelected)
        app.terminate()
        app.launch()
        tap(app.buttons["tab.professional"])
        tap(app.buttons["tests.reading"])
        tap(app.buttons["reading.resume"])
        XCTAssertTrue(last.waitForExistence(timeout: 5) && last.isSelected)
        reveal(field)
        XCTAssertEqual(field.value as? String, "self-service machines")
        tap(app.buttons["reading.progress"])
        tap(app.buttons["第 1 题 · 已答"])
        XCTAssertTrue(first.waitForExistence(timeout: 5) && first.isSelected)
    }

    func testSubmitsReadingAndReopensWritingDraft() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["tab.professional"])
        tap(app.buttons["tests.reading"])
        tap(app.buttons["reading.set.library-evenings"])
        tap(app.buttons["reading.begin"])
        XCTAssertTrue(app.buttons["reading.mark"].waitForExistence(timeout: 5))
        capture("阅读作答原文")
        let questions = app.buttons["reading.panel.questions"]
        if questions.exists { tap(questions) }
        else { tap(app.buttons["reading.show-questions"]) }
        let choice = app.buttons["reading.answer.library-evenings-q1.false"]
        XCTAssertTrue(choice.waitForExistence(timeout: 5))
        capture("阅读作答题目")
        tap(choice)
        XCTAssertFalse(app.descendants(matching: .any)["reading.analysis.library-evenings-q1"].exists)
        tap(app.buttons["reading.submit"])
        tap(app.buttons["test.confirmSubmit"])
        XCTAssertTrue(app.descendants(matching: .any)["reading.score"].firstMatch.waitForExistence(timeout: 6))
        XCTAssertTrue(app.descendants(matching: .any)["reading.analysis.library-evenings-q1"].firstMatch.exists)
        capture("阅读结果")
        tap(app.buttons["reading.analysis.library-evenings-q1"])
        tap(app.buttons["favorite.toggle"])
        openFavorites()
        let savedQuestion = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'favorites.item.'")).firstMatch
        tap(savedQuestion)
        XCTAssertTrue(app.staticTexts["The library will open earlier on Saturdays."].waitForExistence(timeout: 6))
        tap(app.buttons["tab.professional"])

        for _ in 0..<5 where !app.buttons["tests.writing"].exists { tap(app.navigationBars.buttons.firstMatch) }
        tap(app.buttons["tests.writing"])
        tap(app.buttons["writing.task.study-spaces"])
        tap(app.buttons["writing.start"])
        XCTAssertFalse(app.descendants(matching: .any)["writing.reference"].exists)
        let draft = app.textViews["writing.essay"]
        tap(draft)
        draft.typeText("Public study rooms help students who need a quiet place.")
        XCTAssertTrue(app.staticTexts["草稿已保存"].waitForExistence(timeout: 7))

        app.terminate()
        app.launch()
        tap(app.buttons["tab.professional"])
        tap(app.buttons["tests.writing"])
        tap(app.buttons["writing.task.study-spaces"])
        tap(app.buttons["writing.start"])
        XCTAssertTrue(draft.waitForExistence(timeout: 6))
        XCTAssertEqual(draft.value as? String, "Public study rooms help students who need a quiet place.")
        tap(app.buttons["writing.submit"])
        tap(app.buttons["test.confirmSubmit"])
        XCTAssertTrue(app.staticTexts["写作结果与自评"].waitForExistence(timeout: 7))
        tap(app.buttons["writing.saveReview"])
        XCTAssertTrue(app.staticTexts["自评已保存"].exists)
        capture("写作结果与自评")
    }

    func testTaskOneFigureCanZoomAndTimedDraftRestores() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["tab.professional"])
        tap(app.buttons["tests.writing"])
        tap(app.buttons["Task 1"])
        tap(app.buttons["writing.task.br-wp-core-ac1-bar-transport-modes"])
        let figure = app.buttons["question.context.figure"]
        tap(figure)
        XCTAssertTrue(app.navigationBars["题目示意图"].waitForExistence(timeout: 5))
        tap(app.buttons["放大"])
        capture("Task 1 图表放大")
        tap(app.buttons["完成"])
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "150")).firstMatch.exists)
        tap(app.buttons["writing.start"])
        let draft = app.textViews["writing.essay"]
        tap(draft)
        draft.typeText("Overall, the proportion of residents travelling by train increased.")
        XCTAssertTrue(app.staticTexts["草稿已保存"].waitForExistence(timeout: 7))
        app.terminate()
        app.launch()
        tap(app.buttons["tab.professional"])
        tap(app.buttons["tests.writing"])
        tap(app.buttons["Task 1"])
        tap(app.buttons["writing.task.br-wp-core-ac1-bar-transport-modes"])
        tap(app.buttons["writing.start"])
        XCTAssertTrue(draft.waitForExistence(timeout: 6))
        XCTAssertEqual(draft.value as? String, "Overall, the proportion of residents travelling by train increased.")
        capture("Task 1 草稿恢复")
    }

    func testWritingModelsOpenFromTasksResultsAndFavoritesAndStayHiddenDuringATest() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["tab.professional"])
        tap(app.buttons["tests.writing"])
        tap(app.buttons["Task 1"])
        tap(app.buttons["writing.task.br-wp-core-ac1-bar-transport-modes"])
        let toggle = app.buttons["writing.modelEssay.toggle"]
        let first = app.staticTexts["writing.modelEssay.paragraph.1"]
        tap(toggle)
        reveal(first)
        XCTAssertTrue(first.label.lowercased().contains("transport") || first.label.lowercased().contains("travel"))
        capture("写作 Task 1 图表范文")
        tap(app.navigationBars.buttons["BackButton"])
        tap(app.buttons["Task 2"])
        tap(app.buttons["writing.task.study-spaces"])
        tap(toggle)
        reveal(first)
        let opening = first.label
        XCTAssertGreaterThan(opening.count, 120)
        capture("写作 Task 2 完整范文")
        let favorite = app.buttons["writing.modelEssay.favorite"]
        tap(favorite)
        XCTAssertEqual(favorite.value as? String, "已收藏")
        openFavorites()
        let saved = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'favorites.item.'")).firstMatch
        tap(saved)
        XCTAssertEqual(first.label, opening)
        tap(app.buttons["tab.professional"])
        tap(app.buttons["writing.start"])
        XCTAssertFalse(toggle.exists)
        XCTAssertFalse(first.exists)
        tap(app.buttons["tab.profile"])
        XCTAssertTrue(app.staticTexts["writing.modelEssay.locked"].waitForExistence(timeout: 5))
        XCTAssertFalse(first.exists)
        tap(app.buttons["tab.professional"])
        tap(app.textViews["writing.essay"])
        app.textViews["writing.essay"].typeText("A public reading room gives local residents a quiet place to work.")
        tap(app.buttons["writing.submit"])
        tap(app.buttons["test.confirmSubmit"])
        tap(toggle)
        XCTAssertEqual(first.label, opening)
    }

    func testPartThreeOpensDiscussionWithoutAIRequirement() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["tab.professional"])
        tap(app.buttons["tests.speaking"])
        tap(app.buttons["Part 3"])
        tap(app.buttons["speakingTests.task.br-card-p3-festivals-change-801"])
        capture("Part 3 讨论题组")
        tap(app.buttons["speakingTests.start"])
        XCTAssertTrue(app.buttons["speaking.startRecording"].waitForExistence(timeout: 7))
        XCTAssertFalse(app.buttons["生成 AI 评估"].exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "traditional celebrations")).firstMatch.exists)
        capture("Part 3 作答")
    }

    func testBookmarksOpenTheirOriginalContentAcrossRelaunch() {
        launch()
        tap(app.buttons["onboarding.save"])
        capture("新版基础学习首页")
        tap(app.buttons["foundation.articles"])
        tap(app.buttons["articles.item.article-shared-table"])
        tap(app.buttons["articles.favorite"])
        XCTAssertTrue(app.buttons.matching(identifier: "articles.favorite").matching(NSPredicate(format: "label == %@", "取消收藏文章")).firstMatch.waitForExistence(timeout: 6))
        app.terminate()
        app.launch()
        tap(app.buttons["foundation.vocabulary"])
        tap(app.buttons["foundation.vocabulary.book"])
        tap(app.buttons["雅思基础 · 25 个示例用法"])
        tap(vocabularySearchField)
        vocabularySearchField.typeText("read\n")
        tap(app.buttons["foundation.vocabulary.word.read"])
        tap(app.buttons["foundation.vocabulary.favoriteEntry"])
        tap(app.buttons["vocabulary.definitions.expand"])
        tap(app.buttons["vocabulary.usage"])
        tap(app.buttons["过去式 / 过去分词"])
        tap(app.buttons["foundation.vocabulary.favoriteUsage"])
        openFavorites()
        XCTAssertTrue(app.staticTexts["3 项已收藏"].waitForExistence(timeout: 6))
        capture("收藏主页面")
        tap(app.buttons["favorites.categories"])
        tap(app.buttons["favorites.filter.用法"])
        let items = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'favorites.item.'"))
        XCTAssertEqual(items.count, 1)
        tap(items.firstMatch)
        XCTAssertTrue(app.staticTexts["I read the whole article yesterday."].waitForExistence(timeout: 6))
        tap(app.buttons["foundation.vocabulary.favoriteUsage"])
        tap(app.navigationBars.buttons["BackButton"])
        XCTAssertTrue(app.staticTexts["没有匹配的收藏"].waitForExistence(timeout: 6))
        tap(app.buttons["favorites.categories"])
        tap(app.buttons["favorites.filter.文章"])
        tap(items.firstMatch)
        XCTAssertTrue(app.buttons.matching(identifier: "articles.favorite").matching(NSPredicate(format: "label == %@", "取消收藏文章")).firstMatch.waitForExistence(timeout: 6))
        tap(app.buttons["articles.favorite"])
        app.terminate()
        app.launch()
        openFavorites()
        XCTAssertTrue(app.staticTexts["1 项已收藏"].waitForExistence(timeout: 6))
        tap(app.searchFields["favorites.search"])
        app.searchFields["favorites.search"].typeText("read\n")
        XCTAssertEqual(items.count, 1)
        tap(items.firstMatch)
        XCTAssertTrue(app.buttons.matching(identifier: "foundation.vocabulary.favoriteEntry").matching(NSPredicate(format: "label CONTAINS %@", "已收藏")).firstMatch.waitForExistence(timeout: 6))
    }

    func testWebBookmarkCanBeFoundByURLWithoutRemovingItsResource() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["tab.profile"])
        tap(app.buttons["profile.data"])
        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "我的资源库")).firstMatch)
        tap(app.buttons["外部链接"])
        tap(app.buttons["收藏链接"])
        let title = app.textFields["资料名称"]
        tap(title)
        title.typeText("Dictionary notes")
        let address = app.textFields["来源网址"]
        tap(address)
        address.typeText("https://example.org/lexicon\n")
        tap(app.buttons["收藏链接"])
        tap(app.navigationBars.buttons["BackButton"])
        tap(app.navigationBars.buttons["BackButton"])
        tap(app.buttons["profile.favorites"])
        tap(app.searchFields["favorites.search"])
        app.searchFields["favorites.search"].typeText("lexicon\n")
        let found = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'favorites.item.'")).firstMatch
        tap(found)
        XCTAssertTrue(app.staticTexts["Dictionary notes"].waitForExistence(timeout: 6))
        tap(app.buttons["resources.favoriteLink"])
        app.terminate()
        app.launch()
        openFavorites()
        XCTAssertTrue(app.staticTexts["还没有收藏"].waitForExistence(timeout: 6))
        tap(app.navigationBars.buttons["BackButton"])
        tap(app.buttons["profile.data"])
        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "我的资源库")).firstMatch)
        tap(app.buttons["外部链接"])
        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Dictionary notes")).firstMatch)
        tap(app.buttons["resources.favoriteLink"])
        tap(app.navigationBars.buttons["BackButton"])
        tap(app.navigationBars.buttons["BackButton"])
        tap(app.navigationBars.buttons["BackButton"])
        tap(app.buttons["profile.favorites"])
        XCTAssertTrue(app.staticTexts["1 项已收藏"].waitForExistence(timeout: 6))
    }

    func testSpeakingModelAnswersAreAvailableInStudyAndHiddenInFormalPreparation() {
        launch()
        tap(app.buttons["onboarding.save"])
        tap(app.buttons["tab.professional"])
        tap(app.buttons["tests.speaking"])
        tap(app.buttons["Part 1"])
        tap(app.buttons["speakingTests.task.speaking-part1-weekends"])
        let reference = app.buttons["speaking.modelResponse.toggle"]
        let first = app.staticTexts["speaking.modelResponse.answer.1"]
        let second = app.staticTexts["speaking.modelResponse.answer.2"]
        XCTAssertFalse(first.exists)
        tap(reference)
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        XCTAssertFalse(first.label.isEmpty)
        XCTAssertTrue(app.staticTexts["speaking.modelResponse.question.2"].label.hasPrefix("2."))
        XCTAssertNotEqual(first.label, second.label)
        reveal(first)
        capture("口语 Part 1 逐题参考回答")
        tap(reference)
        tap(app.buttons["speakingTests.start"])
        XCTAssertTrue(app.buttons["speaking.startRecording"].waitForExistence(timeout: 6))
        XCTAssertFalse(reference.exists)
        XCTAssertFalse(first.exists)
        tap(app.navigationBars.buttons["BackButton"])
        tap(app.buttons["speakingTests.practice"])
        tap(reference)
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        tap(app.navigationBars.buttons["BackButton"])
        tap(app.navigationBars.buttons["BackButton"])

        tap(app.buttons["speaking.shortPractice"])
        tap(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'shortSpeaking.task.'")).firstMatch)
        tap(reference)
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        tap(app.navigationBars.buttons["BackButton"])
        tap(app.navigationBars.buttons["BackButton"])

        tap(app.buttons["Part 3"])
        tap(app.buttons["speakingTests.task.br-card-p3-festivals-change-801"])
        tap(reference)
        let discussionQuestion = app.staticTexts["speaking.modelResponse.question.1"]
        XCTAssertTrue(discussionQuestion.waitForExistence(timeout: 6))
        XCTAssertTrue(discussionQuestion.label.contains("Why do some traditional celebrations survive"))
        XCTAssertFalse(first.label.isEmpty)
        XCTAssertNotEqual(first.label, second.label)
        tap(app.navigationBars.buttons["BackButton"])

        tap(app.buttons["Part 2"])
        tap(app.buttons["speakingTests.task.speaking-skill-part-2"])
        tap(reference)
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["speaking.modelResponse.question.1"].label.contains("Describe a skill you learned"))
        XCTAssertGreaterThan(first.label.split(whereSeparator: \.isWhitespace).count, 70)
        reveal(first)
        capture("口语 Part 2 参考范文")
        let modelText = first.label
        let favorite = app.buttons["speaking.modelResponse.favorite"]
        tap(favorite)
        XCTAssertEqual(favorite.value as? String, "已收藏")
        openFavorites()
        tap(app.buttons["favorites.categories"])
        tap(app.buttons["favorites.filter.范文"])
        let bookmarks = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'favorites.item.'"))
        XCTAssertEqual(bookmarks.count, 1)
        tap(bookmarks.firstMatch)
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        XCTAssertEqual(first.label, modelText)
        XCTAssertEqual(favorite.value as? String, "已收藏")
        tap(app.navigationBars.buttons["BackButton"])
        tap(app.buttons["tab.professional"])
        tap(app.buttons["speakingTests.start"])
        tap(app.buttons["speaking.startPreparation"])
        XCTAssertFalse(reference.exists)
        tap(app.navigationBars.buttons["BackButton"])
        XCTAssertFalse(reference.exists)
        tap(app.buttons["tab.profile"])
        tap(bookmarks.firstMatch)
        let locked = app.descendants(matching: .any).matching(identifier: "speaking.modelResponse.locked").firstMatch
        XCTAssertTrue(locked.waitForExistence(timeout: 6))
        XCTAssertFalse(first.exists)
        XCTAssertFalse(favorite.exists)
    }

    private var vocabularySearchField: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "foundation.vocabulary.search").firstMatch
    }

    private func launch(extra: [String] = []) {
        app.launchArguments = ["-mola-ui-test-session", UUID().uuidString] + extra
        app.launch()
    }

    private func openFavorites() {
        tap(app.buttons["tab.profile"])
        tap(app.buttons["profile.favorites"])
    }

    private func openListeningPractice() {
        tap(app.buttons["tab.professional"])
        tap(app.buttons["tests.listening"])
        tap(app.buttons["listening.shortPractice"])
    }

    private func openSpeakingPractice() {
        tap(app.buttons["tab.professional"])
        tap(app.buttons["tests.speaking"])
        tap(app.buttons["speaking.shortPractice"])
    }

    private func enterAnswer(_ answer: String, for questionID: String) {
        let field = app.textFields["answer.\(questionID).text"]
        tap(field)
        field.typeText(answer + "\n")
    }

    private func choose(_ question: String, _ option: String) {
        let answer = app.buttons["answer.\(question).\(option)"]
        tap(answer)
        XCTAssertTrue(answer.isSelected)
        tap(app.buttons["lesson.checkAnswer.\(question)"])
    }

    private func reveal(_ element: XCUIElement) {
        if element.waitForExistence(timeout: 1), element.isHittable { return }
        for _ in 0..<5 {
            app.swipeUp()
            if element.exists && element.isHittable { return }
        }
        for _ in 0..<5 {
            app.swipeDown()
            if element.exists && element.isHittable { return }
        }
    }

    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        reveal(element)
        XCTAssertTrue(element.exists, "未找到控件 \(element)", file: file, line: line)
        XCTAssertTrue(element.isHittable, "控件无法点击 \(element)", file: file, line: line)
        element.tap()
    }

    private func capture(_ title: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = title
        image.lifetime = .keepAlways
        add(image)
    }
}
