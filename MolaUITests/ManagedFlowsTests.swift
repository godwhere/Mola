import XCTest

@MainActor
final class ManagedFlowsTests: XCTestCase {
    private let app = XCUIApplication()

    func testVocabularyCOSPilotCachesAndDownloadsWholeBook() async throws {
        guard let fixture = ProcessInfo.processInfo.environment["MOLA_VOCAB_UI_ORIGIN"] else {
            throw XCTSkip("This flow requires the loopback COS substitute.")
        }
        let mediaOrigin = ProcessInfo.processInfo.environment["MOLA_VOCAB_UI_DOWNLOAD_ORIGIN"] ?? fixture
        let usesLocalObjects = mediaOrigin == fixture
        func network(offline: Bool) async throws -> [String: Int] {
            let url = try XCTUnwrap(URL(string: "\(fixture)/fixture/vocabulary-network?offline=\(offline)"))
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            return json.compactMapValues { $0 as? Int }
        }
        func playExample(_ accent: String) {
            tap("vocabulary.example.audio.\(accent)")
            let playing = app.staticTexts["vocabulary.audio.playing"]
            XCTAssertTrue(playing.waitForExistence(timeout: 15))
            XCTAssertEqual(playing.value as? String, "example:\(accent):schedule:default")
        }
        func openPilotEntry() {
            tap("tab.learn")
            tap("foundation.vocabulary")
            let search = app.searchFields["foundation.vocabulary.search"]
            tap(search)
            search.typeText("schedule\n")
            tap("foundation.vocabulary.word.schedule")
            XCTAssertTrue(app.staticTexts["I made a study schedule for the week."].waitForExistence(timeout: 7))
        }
        func openVocabularySettings() {
            tap("tab.profile")
            tap("profile.preferences")
            tap("preferences.vocabulary")
        }

        let initial = try await network(offline: false)
        try launchPartition(UUID(), needsOnboarding: true, extraArguments: ["-mola-vocab-test-origin", mediaOrigin])
        try signIn()
        tap(app.navigationBars.buttons["BackButton"])
        openVocabularySettings()
        tap("vocabulary.settings.book")
        tap("雅思基础 · 25 个示例用法")
        tap("保存")
        openPilotEntry()
        playExample("british")
        let cached = try await network(offline: true)
        XCTAssertEqual(cached["clip"], try XCTUnwrap(initial["clip"]) + (usesLocalObjects ? 1 : 0))
        XCTAssertEqual(cached["sign"], try XCTUnwrap(initial["sign"]) + 1)

        app.terminate()
        app.launch()
        openPilotEntry()
        playExample("british")
        let replayed = try await network(offline: true)
        XCTAssertEqual(replayed, cached)
        tap("vocabulary.example.audio.american")
        XCTAssertTrue(app.staticTexts["发音下载服务暂时不可用，请稍后重试。"].waitForExistence(timeout: 8))

        let beforeBook = try await network(offline: false)
        openVocabularySettings()
        XCTAssertEqual(app.buttons["vocabulary.settings.book"].value as? String, "雅思基础 · 25 个示例用法")
        tap("vocabulary.offline.download")
        let ready = app.descendants(matching: .any).matching(identifier: "vocabulary.offline.ready").firstMatch
        XCTAssertTrue(ready.waitForExistence(timeout: 35), app.debugDescription)
        let installed = try await network(offline: true)
        XCTAssertEqual(installed["sign"], try XCTUnwrap(beforeBook["sign"]) + 2)
        XCTAssertEqual(installed["pack"], try XCTUnwrap(beforeBook["pack"]) + (usesLocalObjects ? 2 : 0))
        XCTAssertEqual(installed["clip"], beforeBook["clip"])

        app.terminate()
        app.launch()
        openPilotEntry()
        playExample("american")
        let playedOffline = try await network(offline: true)
        XCTAssertEqual(playedOffline, installed)
        _ = try await network(offline: false)
    }

    func testMigrateWritingAndReceiveManagedFeedback() throws {
        try launchNewPartition()
        tap("tab.professional")
        tap("tests.writing")
        tap("writing.task.study-spaces")
        tap("writing.start")
        let essay = app.textViews["writing.essay"]
        tap(essay)
        essay.typeText("Public study rooms help students focus. A quiet room offers a place to read and prepare for class.")
        XCTAssertTrue(app.staticTexts["草稿已保存"].waitForExistence(timeout: 7))
        app.terminate()
        app.launch()
        tap("tab.professional")
        tap("tests.writing")
        tap("writing.task.study-spaces")
        tap("writing.start")
        tap("writing.submit")
        tap("test.confirmSubmit")
        XCTAssertTrue(app.staticTexts["写作结果与自评"].waitForExistence(timeout: 7))
        XCTAssertFalse(app.buttons["managed.assessment"].exists)

        try signIn()
        tap("managed.sync")
        tap("managed.prepareImport")
        tap("managed.resumeImport")
        tap("上传选定记录")
        XCTAssertTrue(app.staticTexts["本机档案恢复副本"].waitForExistence(timeout: 16))
        tap("managed.selectArchive")

        openFeedback()
        tap("managed.preflightAssessment")
        tap("同意并发送")
        XCTAssertTrue(app.staticTexts["已收到反馈"].waitForExistence(timeout: 22))
        XCTAssertTrue(app.staticTexts["已使用 1 次"].exists)
    }

    func testRestartFindsAndWithdrawsUnacceptedAssessmentConsent() throws {
        guard ProcessInfo.processInfo.environment["MOLA_MANAGED_UI_ASSESSMENT_INTERRUPTED"] == "1" else {
            throw XCTSkip("This flow requires the isolated assessment interruption fixture.")
        }
        try launchNewPartition()
        try signIn()
        tap("tab.professional")
        tap("tests.writing")
        tap("writing.task.study-spaces")
        tap("writing.start")
        let essay = app.textViews["writing.essay"]
        tap(essay)
        essay.typeText("Public study rooms help students focus. A quiet room offers a place to read and prepare for class.")
        if app.keyboards.firstMatch.exists { tap("收起键盘") }
        tap("writing.submit")
        tap("test.confirmSubmit")

        tap("managed.assessment")
        tap("managed.preflightAssessment")
        tap("取消发送")
        XCTAssertFalse(app.buttons["managed.revokeAssessmentConsent"].exists)
        tap("managed.preflightAssessment")
        tap("同意并发送")
        XCTAssertTrue(app.staticTexts["云服务暂不可用，请稍后重试。"].waitForExistence(timeout: 10))
        app.terminate()
        app.launch()

        openFeedback()
        let pending = app.descendants(matching: .any).matching(identifier: "managed.assessmentPendingConsent").firstMatch
        XCTAssertTrue(pending.waitForExistence(timeout: 10))
        tap("managed.revokeAssessmentConsent")
        tap("确认撤回")
        XCTAssertTrue(app.staticTexts["已撤回本次授权"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["managed.revokeAssessmentConsent"].exists)

        tap("managed.preflightAssessment")
        tap("同意并发送")
        XCTAssertTrue(app.staticTexts["已收到反馈"].waitForExistence(timeout: 22))
        XCTAssertTrue(app.staticTexts["已使用 1 次"].exists)
        tap("managed.revokeAssessmentConsent")
        tap("确认撤回")
        XCTAssertTrue(app.staticTexts["已撤回本次授权"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["已收到反馈"].exists)
        XCTAssertTrue(app.staticTexts["已使用 1 次"].exists)
    }

    func testChangedAssessmentDisclosureRequiresFreshConfirmationBeforeUpload() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOLA_MANAGED_UI_DISCLOSURE_CHANGED"] == "1" else {
            throw XCTSkip("This flow requires the isolated assessment disclosure fixture.")
        }
        let origin = try XCTUnwrap(URL(string: XCTUnwrap(environment["MOLA_MANAGED_UI_URL"])))
        XCTAssertEqual(origin.host, "127.0.0.1")
        let key = try XCTUnwrap(environment["MOLA_MANAGED_UI_KEY"])

        struct Evidence: Decodable {
            let consents: Int
            let inputs: Int
            let jobs: Int
            let inputPosts: Int
        }
        func fixture(_ method: String) async throws -> Evidence {
            var request = URLRequest(url: origin.appending(path: "fixture/disclosure"))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Mola-Test-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Evidence.self, from: data)
        }

        try launchNewPartition()
        try signIn()
        let essay = openWritingDraft()
        tap(essay)
        essay.typeText("Public study rooms help students concentrate. A quiet room offers a place to read and prepare for class.")
        if app.keyboards.firstMatch.exists { tap("收起键盘") }
        tap("writing.submit")
        tap("test.confirmSubmit")
        tap("managed.assessment")
        tap("managed.preflightAssessment")
        XCTAssertTrue(app.buttons["同意并发送"].waitForExistence(timeout: 6))
        _ = try await fixture("POST")
        tap("同意并发送")
        XCTAssertTrue(app.staticTexts["请核对当前的发送范围并重新授权。"].waitForExistence(timeout: 10))
        let updatedDisclosure = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "联调服务更新后的保留说明。")).firstMatch
        XCTAssertTrue(updatedDisclosure.waitForExistence(timeout: 8))
        let rejected = try await fixture("GET")
        XCTAssertEqual(rejected.consents, 0)
        XCTAssertEqual(rejected.inputPosts, 0)
        XCTAssertEqual(rejected.jobs, 0)

        tap("managed.preflightAssessment")
        tap("同意并发送")
        XCTAssertTrue(app.staticTexts["已收到反馈"].waitForExistence(timeout: 22))
        XCTAssertTrue(app.staticTexts["已使用 1 次"].exists)
        let accepted = try await fixture("GET")
        XCTAssertEqual(accepted.consents, 1)
        XCTAssertEqual(accepted.inputPosts, 1)
        XCTAssertEqual(accepted.inputs, 1)
        XCTAssertEqual(accepted.jobs, 1)
    }

    func testRestartRecoversCommittedImportAndKeepsBothDrafts() throws {
        guard ProcessInfo.processInfo.environment["MOLA_MANAGED_UI_IMPORT_INTERRUPTED"] == "1" else {
            throw XCTSkip("This flow requires the isolated import interruption fixture.")
        }
        try launchNewPartition()
        tap("tab.professional")
        tap("tests.writing")
        tap("writing.task.study-spaces")
        tap("writing.start")
        let essay = app.textViews["writing.essay"]
        tap(essay)
        essay.typeText("A quiet study room helps students focus.")
        XCTAssertTrue(app.staticTexts["草稿已保存"].waitForExistence(timeout: 7))
        app.terminate()
        app.launch()

        try signIn()
        tap("managed.sync")
        tap("managed.prepareImport")
        XCTAssertTrue(app.buttons["managed.resumeImport"].waitForExistence(timeout: 10))
        tap("tab.professional")
        tap("tests.writing")
        tap("writing.task.study-spaces")
        tap("writing.start")
        tap(essay)
        essay.typeText(" A lamp can improve the reading area.")
        XCTAssertTrue(app.staticTexts["草稿已保存"].waitForExistence(timeout: 7))
        app.terminate()
        app.launch()

        tap("tab.profile")
        tap("profile.managed")
        tap("managed.sync")
        tap("managed.resumeImport")
        tap("上传选定记录")
        XCTAssertTrue(app.staticTexts["云服务暂不可用，请稍后重试。"].waitForExistence(timeout: 16))
        app.terminate()
        app.launch()

        XCTAssertTrue(app.staticTexts["本机档案恢复副本"].waitForExistence(timeout: 20))
        tap("managed.selectArchive")
        tap("tab.profile")
        tap("profile.managed")
        tap("managed.sync")
        tap("managed.conflicts")
        XCTAssertTrue(app.staticTexts["同一草稿有两份修订"].waitForExistence(timeout: 10))

        tap(app.navigationBars.buttons.firstMatch)
        tap(app.navigationBars.buttons.firstMatch)
        tap("managed.selectArchive")
        XCTAssertTrue(app.staticTexts["本机档案恢复副本"].waitForExistence(timeout: 8))
        tap("managed.newPersonalArchive")
        tap("保存副本并新建")
        tap("onboarding.save")
        tap("tab.profile")
        tap("profile.data")
        tap("恢复与清理")
        XCTAssertTrue(app.buttons["managed.archivedRecovery"].waitForExistence(timeout: 8))
    }

    func testPausedCloudDraftSurvivesColdLaunchAndBecomesParallelRevision() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOLA_MANAGED_UI_SYNC_PAUSE"] == "1" else {
            throw XCTSkip("This flow requires the isolated sync pause fixture.")
        }
        let origin = try XCTUnwrap(URL(string: XCTUnwrap(environment["MOLA_MANAGED_UI_URL"])))
        XCTAssertEqual(origin.host, "127.0.0.1")
        let key = try XCTUnwrap(environment["MOLA_MANAGED_UI_KEY"])

        struct DraftEvidence: Decodable {
            let reads: Int
            let pushes: Int
            let text: String
            let branches: [String]
        }
        func evidence(method: String = "GET") async throws -> DraftEvidence {
            var request = URLRequest(url: origin.appending(path: "fixture/draft"))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Mola-Test-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(DraftEvidence.self, from: data)
        }
        try launchNewPartition()
        try signIn()
        tap("managed.selectArchive")
        openManagedSync()
        tap("managed.enableSync")
        tap("启用所选范围")

        let firstText = "The first version recommends quiet rooms."
        let editor = openWritingDraft()
        tap(editor)
        editor.typeText(firstText)
        XCTAssertTrue(app.staticTexts["草稿已保存"].waitForExistence(timeout: 8))
        if app.buttons["收起键盘"].exists { tap("收起键盘") }
        openManagedSync()
        tap("managed.syncNow")
        tap("暂停同步")
        let original = try await evidence()
        XCTAssertEqual(original.text, firstText)
        XCTAssertTrue(original.branches.isEmpty)

        tap("tab.professional")
        let pausedEditor = app.textViews["writing.essay"]
        XCTAssertTrue(pausedEditor.waitForExistence(timeout: 8))
        tap(pausedEditor)
        pausedEditor.typeText(" A local edit keeps the reading area.")
        XCTAssertTrue(app.staticTexts["草稿已保存"].waitForExistence(timeout: 8))
        let local = try XCTUnwrap(pausedEditor.value as? String)
        XCTAssertTrue(local.contains("A local edit keeps the reading area."))
        app.terminate()
        let peer = try await evidence(method: "POST")
        XCTAssertEqual(peer.pushes, original.pushes)
        let peerText = "The peer recommends desks for group study."
        XCTAssertEqual(peer.text, peerText)

        app.launch()
        let reopened = openWritingDraft()
        XCTAssertEqual(reopened.value as? String, local)
        openManagedSync()
        XCTAssertTrue(app.staticTexts["同步已暂停"].exists)
        let paused = try await evidence()
        XCTAssertEqual(paused.reads, original.reads)
        XCTAssertEqual(paused.pushes, original.pushes)
        XCTAssertTrue(paused.branches.isEmpty)

        tap("managed.pull")
        XCTAssertTrue(app.buttons["managed.enableSync"].wait(for: \.isEnabled, toEqual: true, timeout: 12))
        let manuallyPulled = try await evidence()
        XCTAssertGreaterThan(manuallyPulled.reads, paused.reads)
        XCTAssertEqual(manuallyPulled.pushes, paused.pushes)

        tap("managed.enableSync")
        tap("启用所选范围")
        tap("managed.conflicts")
        XCTAssertTrue(app.staticTexts["同一草稿有两份修订"].waitForExistence(timeout: 12))
        let resumed = try await evidence()
        XCTAssertEqual(resumed.text, peerText)
        XCTAssertEqual(resumed.branches, [local])
        XCTAssertGreaterThan(resumed.reads, manuallyPulled.reads)
        XCTAssertEqual(resumed.pushes, manuallyPulled.pushes + 1)
    }

    func testManagedWritingAndUsageRoundTripAcrossTwoDevices() throws {
        enum Phase: String { case write, review, verify }
        let environment = ProcessInfo.processInfo.environment
        guard let phase = environment["MOLA_MANAGED_UI_ROUNDTRIP_PHASE"].flatMap(Phase.init(rawValue:)) else {
            throw XCTSkip("This flow runs in order on two independent simulators.")
        }
        let session = try XCTUnwrap(UUID(uuidString: XCTUnwrap(environment["MOLA_MANAGED_UI_ROUNDTRIP_SESSION"])))
        let draft = "Public study rooms help students focus."
        let peerEdit = "Shared desks also support group revision."

        func enableSync() {
            openManagedSync()
            let enable = app.buttons["managed.enableSync"]
            XCTAssertTrue(enable.wait(for: \.isEnabled, toEqual: true, timeout: 12))
            tap(enable)
            tap("启用所选范围")
        }

        func flushSync() {
            openManagedSync()
            let now = app.buttons["managed.syncNow"]
            XCTAssertTrue(now.wait(for: \.isEnabled, toEqual: true, timeout: 12))
            tap(now)
            XCTAssertTrue(now.wait(for: \.isEnabled, toEqual: true, timeout: 15))
        }

        try launchPartition(session, needsOnboarding: phase != .verify)
        if phase != .verify {
            try signIn()
            tap("managed.selectArchive")
            enableSync()
            let editor = openWritingDraft()
            if phase == .review { XCTAssertEqual(editor.value as? String, draft) }
            tap(editor)
            editor.typeText(phase == .write ? draft : " \(peerEdit)")
            XCTAssertTrue(app.staticTexts["草稿已保存"].waitForExistence(timeout: 8))
            if app.buttons["收起键盘"].exists { tap("收起键盘") }
            if phase == .review {
                tap("writing.submit")
                tap("test.confirmSubmit")
                tap("managed.assessment")
                tap("managed.preflightAssessment")
                tap("同意并发送")
                XCTAssertTrue(app.staticTexts["已收到反馈"].waitForExistence(timeout: 24))
                XCTAssertTrue(app.staticTexts["已使用 1 次"].exists)
            }
            flushSync()
            return
        }

        flushSync()
        openWritingResult()
        tap("查看提交的稿件")
        let submitted = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", peerEdit)).firstMatch
        XCTAssertTrue(submitted.waitForExistence(timeout: 8))
        tap("managed.assessment")
        XCTAssertTrue(app.staticTexts["已收到反馈"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["已使用 1 次"].exists)
        tap("tab.profile")
        if app.buttons["managed.enableSync"].exists { tap(app.navigationBars.buttons.firstMatch) }
        tap("managed.usage")
        let balance = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@ AND value == %@", "可用", "15")).firstMatch
        XCTAssertTrue(balance.waitForExistence(timeout: 10))
    }

    func testUsesPeerCreditPackWhenReturningToFeedback() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOLA_MANAGED_UI_PEER_PACK"] == "1" else {
            throw XCTSkip("This flow needs a second simulator to deliver the first pack to its account.")
        }
        let origin = try XCTUnwrap(URL(string: XCTUnwrap(environment["MOLA_MANAGED_UI_URL"])))
        guard origin.host == "127.0.0.1", origin.scheme == "http" else {
            return XCTFail("The peer pack test requires a loopback HTTP origin")
        }
        let subject = try XCTUnwrap(environment["MOLA_MANAGED_UI_SUBJECT"])
        let key = try XCTUnwrap(environment["MOLA_MANAGED_UI_KEY"])

        struct Session: Decodable { let accessToken: String }
        struct Ledger: Decodable {
            struct Source: Decodable, Equatable { let sourceKind: String; let available: Int; let used: Int }
            let available: Int
            let used: Int
            let sources: [Source]
        }
        var signInReader = URLRequest(url: origin.appending(path: "v1/auth/local"))
        signInReader.httpMethod = "POST"
        signInReader.httpBody = try JSONEncoder().encode(["subject": subject])
        signInReader.setValue("application/json", forHTTPHeaderField: "Content-Type")
        signInReader.setValue(key, forHTTPHeaderField: "X-Mola-Test-Key")
        let (login, response) = try await URLSession.shared.data(for: signInReader)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let auth = try JSONDecoder().decode(Session.self, from: login)
        func ledger() async throws -> Ledger {
            var request = URLRequest(url: origin.appending(path: "v1/usage"))
            request.setValue("Bearer \(auth.accessToken)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Ledger.self, from: data)
        }

        try launchNewPartition()
        try signIn()
        let essay = openWritingDraft()
        tap(essay)
        essay.typeText("Public study rooms help students focus. Shared desks offer a place to read and prepare for class.")
        if app.keyboards.firstMatch.exists { tap("收起键盘") }
        tap("writing.submit")
        tap("test.confirmSubmit")
        tap("managed.assessment")
        let submit = app.buttons["managed.preflightAssessment"]
        XCTAssertTrue(submit.waitForExistence(timeout: 9))
        XCTAssertFalse(submit.isEnabled)
        let before = try await ledger()
        XCTAssertEqual(before.available, 0)

        XCUIDevice.shared.press(.home)
        let deadline = ContinuousClock.now.advanced(by: .seconds(100))
        var delivered = try await ledger()
        while delivered.available == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .seconds(1))
            delivered = try await ledger()
        }
        XCTAssertEqual(delivered.sources, [.init(sourceKind: "purchase", available: 12, used: 0)])
        app.activate()
        XCTAssertTrue(submit.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        tap(submit)
        tap("同意并发送")
        XCTAssertTrue(app.staticTexts["已收到反馈"].waitForExistence(timeout: 24))
        XCTAssertTrue(app.staticTexts["已使用 1 次"].exists)
        let settled = try await ledger()
        XCTAssertEqual(settled.available, 11)
        XCTAssertEqual(settled.used, 1)
        XCTAssertEqual(settled.sources, [.init(sourceKind: "purchase", available: 11, used: 1)])
    }

    func testEarlierSpeakingTranscriptKeepsItsFeedbackAndWithdrawalAfterRevision() throws {
        guard ProcessInfo.processInfo.environment["MOLA_MANAGED_UI_SPEAKING_HISTORY"] == "1" else {
            throw XCTSkip("This flow requires a restored speaking attempt and at least two fixture credits.")
        }
        let original = "I studied in the library."
        let addition = "It was quiet."
        let editor = app.textViews["填写这次回答的文字内容"]

        func revealEarlierOnPage(_ element: XCUIElement) {
            let page = app.scrollViews.allElementsBoundByIndex.max { $0.frame.height < $1.frame.height }
                ?? app.scrollViews.firstMatch
            for _ in 0..<5 where !element.isHittable { page.swipeDown(velocity: .slow) }
            tap(element)
        }

        func requestFeedback(text: String, reviewInput: Bool = false) {
            tap("managed.assessment")
            XCTAssertTrue(app.buttons["managed.preflightAssessment"].wait(for: \.isEnabled, toEqual: true, timeout: 10))
            if reviewInput {
                tap("查看题目与作答原文")
                XCTAssertTrue(app.staticTexts[text].exists)
            }
            tap("managed.preflightAssessment")
            tap("同意并发送")
            XCTAssertTrue(app.staticTexts["已收到反馈"].waitForExistence(timeout: 24))
            XCTAssertTrue(app.staticTexts["已使用 1 次"].exists)
            XCTAssertTrue(app.staticTexts["本机联调示例"].exists)
            XCTAssertTrue(app.staticTexts[text].firstMatch.exists)
        }

        try launchNewPartition()
        try signIn()
        tap("managed.selectArchive")
        tap("tab.profile")
        openRestoredRecording()
        tap(editor)
        editor.typeText(original)
        tap("收起键盘")
        tap("保存文本版本")
        requestFeedback(text: original, reviewInput: true)

        tap(app.navigationBars.buttons.firstMatch)
        revealEarlierOnPage(editor)
        editor.typeText(" \(addition) ")
        let edited = try XCTUnwrap(editor.value as? String).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(edited.contains(addition))
        XCTAssertNotEqual(edited, original)
        tap("收起键盘")
        tap("保存文本版本")
        requestFeedback(text: edited)

        app.terminate()
        app.launch()
        tap("tab.profile")
        openRestoredRecording()
        tap("早期文本版本")
        tap("managed.earlierAssessment")
        XCTAssertTrue(app.staticTexts["已收到反馈"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts[original].firstMatch.exists)
        XCTAssertFalse(app.staticTexts[edited].firstMatch.exists)
        tap("managed.revokeAssessmentConsent")
        tap("确认撤回")
        XCTAssertTrue(app.staticTexts["已撤回本次授权"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["managed.revokeAssessmentConsent"].exists)
        XCTAssertTrue(app.staticTexts["已使用 1 次"].exists)

        tap(app.navigationBars.buttons.firstMatch)
        tap("managed.assessment")
        XCTAssertTrue(app.staticTexts["已收到反馈"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts[edited].firstMatch.exists)
        XCTAssertTrue(app.buttons["managed.revokeAssessmentConsent"].exists)
    }

    func testRestoreFeedbackThenDeleteAccountOnPeer() throws {
        guard ProcessInfo.processInfo.environment["MOLA_MANAGED_UI_PEER"] == "1" else {
            throw XCTSkip("This flow uses the account prepared on the first QA simulator.")
        }
        try launchNewPartition()
        try signIn()
        tap("managed.selectArchive")
        openFeedback()
        XCTAssertTrue(app.staticTexts["已收到反馈"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["已使用 1 次"].exists)

        tap("tab.profile")
        tap("profile.managed")
        tap("managed.accountData")
        tap("managed.deleteAccount")
        tap("确认注销")
        tap("tab.profile")
        tap("profile.managed")
        tap("managed.deletionReceipt")
        XCTAssertTrue(app.staticTexts["云端学习数据已清除"].waitForExistence(timeout: 15))
    }

    func testReadsExistingFeedbackWhenAdmissionIsPaused() throws {
        guard ProcessInfo.processInfo.environment["MOLA_MANAGED_UI_PAUSED"] == "1" else {
            throw XCTSkip("This flow requires a completed report and paused admission on the QA server.")
        }
        try launchNewPartition()
        try signIn()
        tap("managed.sync")
        XCTAssertTrue(app.staticTexts["云端上传暂缓。待提交记录保留在本机。"].waitForExistence(timeout: 8))
        tap(app.navigationBars.buttons.firstMatch)
        tap("managed.selectArchive")
        openFeedback()
        XCTAssertTrue(app.staticTexts["已收到反馈"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["已使用 1 次"].exists)
        XCTAssertFalse(app.buttons["managed.preflightAssessment"].exists)
    }

    func testExportsManagedReportsWithCloudSyncOff() throws {
        guard ProcessInfo.processInfo.environment["MOLA_MANAGED_UI_ACCOUNT_EXPORT"] == "1" else {
            throw XCTSkip("This flow requires a seeded account with sync and new feedback disabled.")
        }
        try launchNewPartition()
        try signIn()
        XCTAssertFalse(app.buttons["managed.sync"].exists)
        tap("managed.accountData")
        tap("managed.export")

        let save = app.navigationBars.buttons.matching(NSPredicate(format: "label IN %@", ["Save", "存储", "保存"])).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 15), app.debugDescription)
        tap(save)
        XCTAssertTrue(app.staticTexts["云端学习数据已导出。"].waitForExistence(timeout: 10))
    }

    func testReopenedCommercePageUpdatesAfterServerFinishesPurchaseRestore() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOLA_MANAGED_UI_RESTORE_PENDING"] == "1" else {
            throw XCTSkip("This flow uses a pending restore on the isolated commerce fixture.")
        }
        let origin = try XCTUnwrap(URL(string: XCTUnwrap(environment["MOLA_MANAGED_UI_URL"])))
        XCTAssertEqual(origin.host, "127.0.0.1")
        let key = try XCTUnwrap(environment["MOLA_MANAGED_UI_KEY"])

        func post(_ path: String, status: Int, payload: [String: String]? = nil) async throws -> Data {
            var request = URLRequest(url: origin.appending(path: path))
            request.httpMethod = "POST"
            request.setValue(key, forHTTPHeaderField: "X-Mola-Test-Key")
            if let payload {
                request.httpBody = try JSONEncoder().encode(payload)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, status)
            return data
        }

        func deliverNotification(_ signedPayload: String, available: Int) async throws {
            _ = try await post("v1/webhooks/app-store", status: 202, payload: ["signedPayload": signedPayload])
            let result = try await post("fixture/finish-notification", status: 200)
            XCTAssertEqual(try JSONDecoder().decode([String: Int].self, from: result), ["available": available, "used": 4])
        }

        try launchNewPartition()
        try signIn()
        tap("managed.commerce")
        XCTAssertTrue(app.staticTexts["正在核对当前账号的购买记录。"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["订阅服务期已结束"].exists)

        app.terminate()
        app.launch()
        tap("tab.profile")
        tap("profile.managed")
        tap("managed.commerce")
        XCTAssertTrue(app.staticTexts["正在核对当前账号的购买记录。"].waitForExistence(timeout: 10))

        _ = try await post("fixture/finish-restore", status: 200)
        XCTAssertTrue(app.staticTexts["Plus 已生效"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["购买记录已核对。"].exists)
        XCTAssertTrue(app.staticTexts["可用 AI 次数 16"].waitForExistence(timeout: 5))

        tap(app.navigationBars.buttons.firstMatch)
        try await deliverNotification("restore-fixture-refund", available: 8)
        tap("managed.commerce")
        XCTAssertTrue(app.staticTexts["可用 AI 次数 8"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Plus 已生效"].exists)

        XCUIDevice.shared.press(.home)
        try await deliverNotification("restore-fixture-refund-reversed", available: 16)
        app.activate()
        XCTAssertTrue(app.staticTexts["可用 AI 次数 16"].waitForExistence(timeout: 8))
    }

    func testLoadsOlderCreditPackEntriesWithOriginalTransactionSuffix() throws {
        guard ProcessInfo.processInfo.environment["MOLA_MANAGED_UI_CREDIT_LEDGER"] == "1" else {
            throw XCTSkip("This flow requires an isolated credit ledger fixture.")
        }
        try launchNewPartition()
        try signIn()
        tap("managed.usage")

        let older = app.buttons["managed.usageMore"]
        XCTAssertTrue(older.waitForExistence(timeout: 10))
        let firstPack = app.staticTexts["独立 AI 次数包 · 交易尾号 11223344"].firstMatch
        XCTAssertFalse(firstPack.exists)
        let page = app.scrollViews.firstMatch
        for _ in 0..<7 where !older.isHittable { page.swipeUp(velocity: .fast) }
        tap(older)

        XCTAssertTrue(firstPack.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["独立 AI 次数包 · 交易尾号 99887766"].exists)
        let restored = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "撤销退款并恢复")).firstMatch
        XCTAssertTrue(restored.exists, app.debugDescription)
        XCTAssertFalse(older.exists)
    }

    func testDeletesCloudRecordsWithLearningSyncOff() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOLA_MANAGED_UI_CLOUD_DELETE"] == "1" else {
            throw XCTSkip("This flow uses a seeded account with an uploaded recording and an assessment-only attempt.")
        }
        let recording = try XCTUnwrap(environment["MOLA_MANAGED_UI_RECORDING_ATTEMPT"])
        let assessed = try XCTUnwrap(environment["MOLA_MANAGED_UI_HOSTED_ATTEMPT"])
        let recordingButton = app.buttons["managed.cloudRecordDelete.attempt.\(recording)"]
        let hostedButton = app.buttons["managed.cloudRecordDelete.attempt.\(assessed)"]
        let retained = app.staticTexts["保留的云端学习记录"]
        try launchNewPartition()
        try signIn()
        XCTAssertFalse(app.buttons["managed.sync"].exists)
        tap("managed.accountData")
        tap("managed.cloudRecords")
        XCTAssertTrue(retained.waitForExistence(timeout: 10))

        let confirmation = app.alerts["删除这项云端记录？"]
        let confirm = confirmation.buttons["确认删除"]
        tap(recordingButton)
        XCTAssertTrue(confirm.waitForExistence(timeout: 8), app.debugDescription)
        tap(confirmation.buttons["取消"])
        XCTAssertTrue(recordingButton.exists)
        tap(recordingButton)
        tap(confirm)
        XCTAssertTrue(app.staticTexts["已移除这项云端记录。"].waitForExistence(timeout: 10))
        XCTAssertFalse(recordingButton.exists)

        tap(hostedButton)
        tap(confirm)
        XCTAssertTrue(app.staticTexts["已移除这项云端记录。"].waitForExistence(timeout: 10))
        XCTAssertFalse(hostedButton.exists)
        app.terminate()
        app.launch()
        tap("tab.profile")
        tap("profile.managed")
        tap("managed.accountData")
        tap("managed.cloudRecords")
        XCTAssertTrue(retained.waitForExistence(timeout: 10))
        XCTAssertFalse(recordingButton.exists)
        XCTAssertFalse(hostedButton.exists)
    }

    func testRestoresRecordingFromPlaybackAndRejectsLateDownloadAfterDeletion() throws {
        guard ProcessInfo.processInfo.environment["MOLA_MANAGED_UI_MEDIA_INTERRUPTED"] == "1" else {
            throw XCTSkip("This flow requires the isolated recording download fixture.")
        }
        try launchNewPartition()
        try signIn()
        tap("managed.selectArchive")
        tap("tab.profile")
        openRestoredRecording()

        let play = app.buttons["speaking.playRecording"]
        let download = app.buttons["speaking.downloadCloudRecording"]
        XCTAssertFalse(play.isEnabled)
        tap(download)
        let retry = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND label == %@", "重试下载录音"), object: download)
        XCTAssertEqual(XCTWaiter.wait(for: [retry], timeout: 28), .completed)
        XCTAssertFalse(play.isEnabled)
        tap(download)
        let playable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: play)
        XCTAssertEqual(XCTWaiter.wait(for: [playable], timeout: 12), .completed)
        tap(play)
        let playing = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "暂停回放"), object: play)
        XCTAssertEqual(XCTWaiter.wait(for: [playing], timeout: 3), .completed)

        tap(app.navigationBars.buttons.firstMatch)
        tap(app.navigationBars.buttons.firstMatch)
        tap("profile.managed")
        tap("managed.accountData")
        tap("清除本机云端下载")
        tap("清除本机下载")
        XCTAssertTrue(app.staticTexts["本机云媒体下载已清除。"].waitForExistence(timeout: 8))
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.navigationBars.buttons.firstMatch)
        openRestoredRecording()

        XCTAssertFalse(play.isEnabled)
        tap(download)
        XCTAssertTrue(app.staticTexts["云端原件已删除。"].waitForExistence(timeout: 12))
        XCTAssertFalse(play.isEnabled)

        app.terminate()
        app.launch()
        tap("tab.profile")
        openRestoredRecording()
        XCTAssertTrue(app.staticTexts["云端原件已删除。"].waitForExistence(timeout: 12))
        XCTAssertFalse(download.exists)
        XCTAssertFalse(play.isEnabled)
    }

    func testSignsOutOnColdLaunchWithoutRefreshingSession() throws {
        guard ProcessInfo.processInfo.environment["MOLA_MANAGED_UI_COLD_LOGOUT"] == "1" else {
            throw XCTSkip("This flow uses a loopback service with sync and commerce disabled and assessment availability advertised.")
        }
        try launchNewPartition()
        try signIn()
        app.terminate()
        app.launch()
        tap("tab.profile")
        tap("profile.managed")
        XCTAssertTrue(app.staticTexts["已登录"].waitForExistence(timeout: 10))
        tap("退出当前账号")
        tap("确认退出")
        XCTAssertTrue(app.staticTexts["已退出本机账号和当前会话。"].waitForExistence(timeout: 10))

        app.terminate()
        app.launch()
        tap("tab.profile")
        tap("profile.managed")
        XCTAssertTrue(app.textFields["managed.localSubject"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["已登录"].exists)
    }

    func testOldDeviceClearsDeletedArchiveAfterNormalSessionsArePruned() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOLA_MANAGED_UI_ARCHIVE_REVOKED"] == "1" else {
            throw XCTSkip("This flow requires the isolated archive revocation fixture.")
        }
        let origin = try XCTUnwrap(URL(string: XCTUnwrap(environment["MOLA_MANAGED_UI_URL"])))
        XCTAssertEqual(origin.host, "127.0.0.1")
        let key = try XCTUnwrap(environment["MOLA_MANAGED_UI_KEY"])
        try launchNewPartition()

        let personalDraft = "A quiet library helps me finish my reading."
        let editor = openWritingDraft()
        tap(editor)
        editor.typeText(personalDraft)
        XCTAssertTrue(app.staticTexts["草稿已保存"].waitForExistence(timeout: 8))

        try signIn()
        XCTAssertFalse(app.buttons["managed.sync"].exists)
        tap("managed.selectArchive")
        let cloudEditor = openWritingDraft()
        tap(cloudEditor)
        cloudEditor.typeText("This draft belongs to the cloud archive.")
        XCTAssertTrue(app.staticTexts["草稿已保存"].waitForExistence(timeout: 8))
        if environment["MOLA_MANAGED_UI_ARCHIVE_SIGNED_OUT"] == "1" {
            tap("tab.profile")
            tap("profile.managed")
            tap("退出当前账号")
            tap("确认退出")
        }
        app.terminate()

        var revoke = URLRequest(url: origin.appending(path: "fixture/revoke-archive"))
        revoke.httpMethod = "POST"
        revoke.setValue(key, forHTTPHeaderField: "X-Mola-Test-Key")
        let (_, response) = try await URLSession.shared.data(for: revoke)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)

        app.launch()
        tap("tab.profile")
        tap("profile.managed")
        XCTAssertTrue(app.staticTexts["已清理此设备的注销账号档案。"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["managed.selectArchive"].exists)
        XCTAssertFalse(app.buttons["managed.deletionReceipt"].exists)
        let retained = openWritingDraft()
        XCTAssertTrue((retained.value as? String)?.contains(personalDraft) == true)
    }

    func testReopensSameCloudDraftAfterSessionEnds() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOLA_MANAGED_UI_SESSION_ENDED"] == "1" else {
            throw XCTSkip("This flow requires an isolated ended-session fixture.")
        }
        let origin = try XCTUnwrap(URL(string: XCTUnwrap(environment["MOLA_MANAGED_UI_URL"])))
        XCTAssertEqual(origin.host, "127.0.0.1")
        try launchNewPartition()
        try signIn()
        XCTAssertFalse(app.buttons["managed.sync"].exists)
        tap("managed.selectArchive")
        let editor = openWritingDraft()
        tap(editor)
        let draft = "Keep this cloud draft until I can sign in again."
        editor.typeText(draft)
        XCTAssertTrue(app.staticTexts["草稿已保存"].waitForExistence(timeout: 8))

        app.terminate()
        var revoke = URLRequest(url: origin.appending(path: "fixture/end-session"))
        revoke.httpMethod = "POST"
        revoke.setValue(try XCTUnwrap(environment["MOLA_MANAGED_UI_KEY"]), forHTTPHeaderField: "X-Mola-Test-Key")
        let (_, response) = try await URLSession.shared.data(for: revoke)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)

        app.launch()
        tap("tab.profile")
        tap("profile.managed")
        XCTAssertTrue(app.staticTexts["当前登录已失效。重新登录原账号可继续使用本机档案。"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.textFields["managed.localSubject"].exists)
        XCTAssertFalse(app.staticTexts["已登录"].exists)
        XCTAssertFalse(app.buttons["managed.selectArchive"].exists)
        tap(app.navigationBars.buttons.firstMatch)
        try signIn()
        tap("managed.selectArchive")
        let reopened = openWritingDraft()
        XCTAssertTrue((reopened.value as? String)?.contains(draft) == true)
    }

    private func openWritingDraft() -> XCUIElement {
        tap("tab.professional")
        tap("tests.writing")
        tap("writing.task.study-spaces")
        tap("writing.start")
        return app.textViews["writing.essay"]
    }

    private func openRestoredRecording() {
        tap("profile.history")
        let entry = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "换机恢复示例录音")).firstMatch
        tap(entry)
    }

    private func launchNewPartition() throws {
        try launchPartition(UUID(), needsOnboarding: true)
    }

    private func launchPartition(_ session: UUID, needsOnboarding: Bool, extraArguments: [String] = []) throws {
        guard let server = ProcessInfo.processInfo.environment["MOLA_MANAGED_UI_URL"] else {
            throw XCTSkip("This flow requires the configured loopback test server.")
        }
        continueAfterFailure = false
        app.launchArguments = ["-mola-ui-test-session", session.uuidString, "-mola-server-url", server] + extraArguments
        app.launch()
        if needsOnboarding { tap("onboarding.save") }
    }

    private func signIn() throws {
        let environment = ProcessInfo.processInfo.environment
        let subject = try XCTUnwrap(environment["MOLA_MANAGED_UI_SUBJECT"])
        let key = try XCTUnwrap(environment["MOLA_MANAGED_UI_KEY"])
        tap("tab.profile")
        tap("profile.managed")
        let account = app.textFields["managed.localSubject"]
        tap(account)
        account.typeText(subject)
        let password = app.secureTextFields["managed.localKey"]
        tap(password)
        password.typeText(key + "\n")
        XCTAssertTrue(app.staticTexts["已登录"].waitForExistence(timeout: 10))
    }

    private func openManagedSync() {
        tap("tab.profile")
        if !app.buttons["managed.enableSync"].exists {
            if !app.buttons["managed.sync"].exists { tap("profile.managed") }
            tap("managed.sync")
        }
    }

    private func openFeedback() {
        openWritingResult()
        tap("managed.assessment")
    }

    private func openWritingResult() {
        tap("tab.professional")
        tap("tests.writing")
        tap("writing.task.study-spaces")
        tap("查看上次作答")
    }

    private func tap(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        tap(app.buttons[label].firstMatch, file: file, line: line)
    }

    private func tap(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        if !target.waitForExistence(timeout: 1) || !target.isHittable {
            let scroll = app.scrollViews.firstMatch
            let list = app.collectionViews.firstMatch
            let page = scroll.exists ? scroll : (list.exists ? list : app)
            for _ in 0..<5 where !target.isHittable { page.swipeUp() }
            for _ in 0..<5 where !target.isHittable { page.swipeDown() }
        }
        XCTAssertTrue(target.exists || target.waitForExistence(timeout: 9), file: file, line: line)
        XCTAssertTrue(target.isHittable, file: file, line: line)
        target.tap()
    }
}
