import XCTest

@MainActor
final class CompactDirectoryFlowTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testGrammarSearchExpandsAndPreservesItsDifficulty() {
        launch()
        tap(app.buttons["foundation.grammar"])
        let level = app.buttons["建议难度"]
        let search = app.searchFields["grammar.search"]
        XCTAssertEqual(level.frame.midY, search.frame.midY, accuracy: 3)
        XCTAssertLessThanOrEqual(level.frame.maxX, search.frame.minX)
        XCTAssertFalse(app.buttons["grammar.quickPractice"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '节可离线学习'")).firstMatch.exists)
        capture("目录语法默认")
        tap(level)
        tap(app.buttons["基础 · A1–A2"])
        let idleWidth = search.frame.width
        tap(search)
        search.typeText("主语")
        XCTAssertFalse(level.exists)
        XCTAssertFalse(app.buttons["grammar.quickPractice"].exists)
        XCTAssertTrue(app.buttons["grammar.finishSearch"].isHittable)
        XCTAssertGreaterThan(search.frame.width, idleWidth + 40)
        let lesson = app.buttons["grammar.lesson.sentence-agreement"]
        XCTAssertTrue(lesson.waitForExistence(timeout: 6))
        captureDirectoryKeyboard("目录语法搜索展开", in: app)
        tap(lesson)
        XCTAssertTrue(app.buttons["grammar.start"].waitForExistence(timeout: 6))
        tap(app.navigationBars.buttons["BackButton"])
        XCTAssertEqual(search.value as? String, "主语")
        XCTAssertEqual(level.value as? String, "基础 · A1–A2")
    }

    func testArticleAndFavoriteSearchKeepContentAndFiltersAcrossNavigation() {
        launch()
        tap(app.buttons["foundation.articles"])
        let level = app.buttons["articles.filter.difficulty"]
        let filters = app.buttons["articles.filters"]
        let articleSearch = app.searchFields["articles.search"]
        XCTAssertEqual(level.frame.midY, articleSearch.frame.midY, accuracy: 3)
        XCTAssertEqual(filters.frame.midY, articleSearch.frame.midY, accuracy: 3)
        XCTAssertLessThanOrEqual(level.frame.maxX, filters.frame.minX)
        XCTAssertLessThanOrEqual(filters.frame.maxX, articleSearch.frame.minX)
        capture("目录文章默认")
        tap(level)
        tap(app.buttons["B1"])
        tap(filters)
        let topic = app.buttons["articles.filter.topic.campus"]
        let length = app.buttons["articles.filter.length.short"]
        let clear = app.buttons["articles.filters.clear"]
        XCTAssertFalse(clear.isEnabled)
        tap(length)
        XCTAssertTrue(length.isSelected)
        tap(length)
        XCTAssertFalse(length.isSelected)
        tap(topic)
        tap(length)
        tap(clear)
        XCTAssertFalse(topic.isSelected)
        XCTAssertFalse(length.isSelected)
        tap(topic)
        XCTAssertTrue(topic.isSelected)
        capture("目录文章筛选")
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH '查看 ' AND label ENDSWITH ' 篇文章'")).firstMatch)
        XCTAssertEqual(filters.value as? String, "已选择 1 项")
        let article = app.buttons["articles.item.article-campus-garden"]
        XCTAssertTrue(article.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["articles.item.article-shared-table"].exists)
        let articleIdleWidth = articleSearch.frame.width
        tap(articleSearch)
        articleSearch.typeText("garden")
        XCTAssertGreaterThan(articleSearch.frame.width, articleIdleWidth + 60)
        XCTAssertFalse(filters.exists)
        XCTAssertFalse(level.exists)
        XCTAssertTrue(app.navigationBars.staticTexts["1 篇文章"].exists)
        captureDirectoryKeyboard("目录文章搜索展开", in: app)
        tap(article)
        tap(app.buttons["articles.favorite"])
        tap(app.navigationBars.buttons["BackButton"])
        XCTAssertEqual(articleSearch.value as? String, "garden")
        XCTAssertEqual(level.value as? String, "B1")
        XCTAssertEqual(filters.value as? String, "已选择 1 项")

        tap(app.buttons["tab.profile"])
        tap(app.buttons["profile.favorites"])
        let category = app.buttons["favorites.categories"]
        let search = app.searchFields["favorites.search"]
        let add = app.buttons["favorites.add"]
        XCTAssertEqual(category.frame.midY, search.frame.midY, accuracy: 3)
        XCTAssertEqual(add.frame.midY, search.frame.midY, accuracy: 3)
        XCTAssertLessThanOrEqual(add.frame.maxX, search.frame.minX)
        capture("目录收藏默认")
        tap(category)
        tap(app.buttons["favorites.filter.文章"])
        XCTAssertEqual(category.value as? String, "文章")
        let idleWidth = search.frame.width
        tap(search)
        search.typeText("garden")
        XCTAssertFalse(category.exists)
        XCTAssertFalse(add.exists)
        XCTAssertGreaterThan(search.frame.width, idleWidth + 60)
        XCTAssertTrue(app.navigationBars.staticTexts["1 项收藏"].exists)
        captureDirectoryKeyboard("目录收藏搜索展开", in: app)
        let saved = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'favorites.item.'")).firstMatch
        tap(saved)
        XCTAssertTrue(app.buttons["articles.favorite"].waitForExistence(timeout: 6))
        tap(app.navigationBars.buttons["BackButton"])
        XCTAssertEqual(category.value as? String, "文章")
        XCTAssertEqual(search.value as? String, "garden")
    }

    func testAccessibilityTypeAllowsSelectingArticleLength() {
        launch(extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
        tap(app.buttons["foundation.articles"])
        let filters = app.buttons["articles.filters"]
        tap(filters)
        let length = app.buttons["articles.filter.length.long"]
        for _ in 0..<4 where !length.isHittable { app.swipeUp() }
        tap(length)
        XCTAssertTrue(length.isSelected)
        capture("目录文章大字号篇幅")
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH '查看 ' AND label ENDSWITH ' 篇文章'")).firstMatch)
        XCTAssertEqual(filters.value as? String, "已选择 1 项")
    }

    func testAccessibilityTypeKeepsDirectorySearchAndFiltersReachable() {
        launch(extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
        tap(app.buttons["tab.profile"])
        tap(app.buttons["profile.favorites"])
        let category = app.buttons["favorites.categories"]
        let search = app.searchFields["favorites.search"]
        tap(category)
        tap(app.buttons["favorites.filter.范文"])
        XCTAssertEqual(category.value as? String, "范文")
        XCTAssertLessThanOrEqual(category.frame.maxY, search.frame.minY + 1)
        tap(search)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(category.exists)
        search.typeText("model")
        tap(app.buttons["favorites.finishSearch"])
        XCTAssertEqual(category.value as? String, "范文")
        XCTAssertEqual(search.value as? String, "model")
    }

    private func launch(extra: [String] = []) {
        app.launchArguments = ["-mola-ui-test-session", UUID().uuidString] + extra
        app.launch()
        tap(app.buttons["onboarding.save"])
    }

    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 6), "找不到控件 \(element)", file: file, line: line)
        if !element.isHittable {
            for _ in 0..<4 where !element.isHittable { app.swipeUp() }
            for _ in 0..<4 where !element.isHittable { app.swipeDown() }
        }
        XCTAssertTrue(element.isHittable, "控件无法点击 \(element)", file: file, line: line)
        element.tap()
    }

    private func capture(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }
}

extension XCTestCase {
    @MainActor
    func captureDirectoryKeyboard(_ name: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        // The system keyboard may exist offscreen while its process animates in.
        let deadline = Date(timeIntervalSinceNow: 8)
        var frames: [CGRect] = []
        let bounds = app.frame
        var height: CGFloat = 0
        repeat {
            frames = app.keyboards.allElementsBoundByIndex.filter(\.exists).map(\.frame)
            height = frames.map { $0.intersection(bounds).height }.max() ?? 0
            if height > 120 { break }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.25))
        } while Date() < deadline
        if height > 120 { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5)) }
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertGreaterThan(height, 120, "键盘区域 \(frames)，应用区域 \(bounds)", file: file, line: line)
    }
}
