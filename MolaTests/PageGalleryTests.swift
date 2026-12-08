import SwiftUI
import XCTest
@testable import Mola

/// Opt-in visual acceptance for production SwiftUI views, including hard-to-reach archive states.
@MainActor
final class PageGalleryTests: XCTestCase {
    private var window: UIWindow!
    private var store: StudyStore!
    private var directory: URL!

    override func setUp() async throws {
        try await super.setUp()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MOLA_CAPTURE_UI"] == "1", "按需生成逐页设计图")
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("MolaGallery-\(UUID())")
        let files = try StudyMediaFiles(root: directory, cacheDirectory: directory.appendingPathComponent("Cache"))
        store = try StudyStore(repository: SwiftDataStudyRepository(url: directory.appendingPathComponent("Study.store")), files: files)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.windowLevel = .normal + 1
        window.overrideUserInterfaceStyle = .light
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        store = nil
        if let directory { try FileManager.default.removeItem(at: directory) }
        try await super.tearDown()
    }

    private func shot<V: View>(_ name: String, _ view: V, wrapInNavigation: Bool = true) async throws {
        let root = Group {
            if wrapInNavigation { NavigationStack { view } }
            else { view }
        }.tint(MolaTheme.link)
        let host = UIHostingController(rootView: root)
        window.rootViewController = host
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(420))
        host.view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let rendered = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true), name)
        }
        let photo = try XCTUnwrap(rendered.jpegData(compressionQuality: 0.87))
        let attachment = XCTAttachment(data: photo, uniformTypeIdentifier: "public.jpeg")
        attachment.name = "Page-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func sampleAudio() throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(forResource: "vocab-schedule-default-british-example", withExtension: "m4a"))
    }

    func testLibraryAndFoundation() async throws {
        let article = ArticleCatalog.sharedTable
        let word = try XCTUnwrap(VocabularyCatalog.entry(id: "read"))
        let usage = try XCTUnwrap(word.lexical?.usages.last)
        try await shot("01", OnboardingView(store: store) { _ in })
        try await shot("02", FoundationLearningHome(store: store))
        try await shot("03", SpecialtyTestsHome(store: store))
        try await shot("83", DailyHome(store: store), wrapInNavigation: false)
        try await shot("04-empty", FavoritesHome(store: store))
        try FavoriteUseCases.save([.word(word), .usage(usage, of: word), .article(article)], in: store)
        try saveStudyExpression(in: store, text: "on the same page", note: "就一件事达成共识", sourceTitle: "个人手动收藏")
        try await shot("04", FavoritesHome(store: store))
        try ResourceUseCases.addLink(title: "Cambridge Dictionary", source: ResourceSource(kind: .external, address: "https://dictionary.cambridge.org"), in: store)
        try await shot("04-links", FavoritesHome(store: store, initialFilter: .link))
        let savedLink = try XCTUnwrap(store.state.resources.items.last)
        try await shot("63-link", ResourceDetailView(store: store, resourceID: savedLink.id))
        try await shot("05", FavoriteDetail(store: store, item: try XCTUnwrap(store.state.learning.expressions.last)))
        try await shot("06", AddStudyExpression(store: store))
        try await shot("07", StudyProfileView(store: store, personal: store))
        try await shot("08", StudyHistoryView(store: store))
        try await shot("09", StudyPreferencesView(store: store))
        try await shot("10", VocabularyWordList(store: store))
        try await shot("11", VocabularyReferenceDetail(store: store, entries: [word], index: 0, preferredAccent: .british, usageID: usage.id))
        try await shot("11-large", VocabularyReferenceDetail(store: store, entries: [word], index: 0, preferredAccent: .british, usageID: usage.id)
            .environment(\.dynamicTypeSize, .accessibility2))
        try await shot("13", VocabularyHome(store: store))
        let group = try XCTUnwrap(VocabularyCatalog.groups.first)
        let legacy = try VocabularyUseCases.open(group, in: store)
        try await shot("15", VocabularySession(store: store, runID: legacy))
        for _ in group.entries { try VocabularyUseCases.advance(runID: legacy, in: store) }
        for entry in group.entries {
            try VocabularyUseCases.select(entry.id, runID: legacy, in: store)
            try VocabularyUseCases.check(runID: legacy, in: store)
            try VocabularyUseCases.advance(runID: legacy, in: store)
        }
        try await shot("16", VocabularyActivityDetail(store: store, activity: try XCTUnwrap(store.state.activity.last)))
        try await shot("17", VocabularySettingsView(store: store))
        try await shot("18", GrammarHome(store: store))
        let grammar = try GrammarUseCases.open(XCTUnwrap(GrammarCatalog.lessons.first), in: store)
        try await shot("19", GrammarSession(store: store, runID: grammar))
        try store.update { try $0.grammar.beginExercises(runID: grammar) }
        try await shot("20", GrammarSession(store: store, runID: grammar))
        let lesson = try XCTUnwrap(store.state.grammar.run(id: grammar)?.lesson)
        try await shot("22", MolaScreen(title: "回看讲解", subtitle: lesson.title, section: .grammar) {
            GrammarExplanation(lesson: lesson, compact: false, initiallyExpanded: true)
        })
        try await shot("23", ArticleHome(store: store))
        try await shot("24", ArticleDetail(store: store, article: article))
        try await shot("24-intensive", ArticleDetail(store: store, article: article, initialMode: .intensive))
        try await shot("24-large", ArticleDetail(store: store, article: article).environment(\.dynamicTypeSize, .accessibility2))
        try await shot("25", ArticleLookupSheet(word: "record", store: store))
        try await shot("26", ArticleDetail(store: store, article: article, initialMode: .aloud))
        let journal = try ArticleUseCases.beginRecording(article: article, paragraphID: article.paragraphs.first?.id, in: store)
        let staging = try ArticleMediaStore(mediaDirectory: store.mediaDirectory).stagingURL(for: journal)
        try FileManager.default.copyItem(at: sampleAudio(), to: staging)
        let recording = try ArticleUseCases.finalizeRecording(journal.id, completion: .completed, in: store)
        try await shot("27", ArticleRecordingDetail(store: store, recordingID: recording.id))
        window.overrideUserInterfaceStyle = .dark
        try await shot("04-dark", FavoritesHome(store: store))
        try await shot("24-dark", ArticleDetail(store: store, article: article))
        window.overrideUserInterfaceStyle = .light
        try await shot("04-large", FavoritesHome(store: store).environment(\.dynamicTypeSize, .accessibility3))
    }

    func testExamsAndResources() async throws {
        let set = try XCTUnwrap(ReadingCatalog.tests.first)
        try await shot("28", ReadingTestsHome(store: store))
        try await shot("29", ReadingFiltersView(filters: .constant(ReadingTestFilters())))
        try await shot("30", ReadingTestDetail(store: store, set: set))
        let readingID = try ReadingUseCases.beginTest(set, in: store)
        try await shot("31", ReadingTestView(store: store, runID: readingID))
        try ReadingUseCases.change(readingID, in: store) { run in
            run.markers = [set.questions[0].evidence]
        }
        try await shot("32", ReadingMarkerEditor(store: store, runID: readingID))
        let reading = try ReadingUseCases.submit(readingID, in: store)
        try await shot("33", ReadingResultsView(store: store, attempt: reading))
        try await shot("34", ReadingQuestionAnalysis(store: store, attempt: reading, question: try XCTUnwrap(set.questions.first), number: 1))
        let listening = try XCTUnwrap(LearningCatalog.listeningTests.first)
        try await shot("35", ListeningTestsHome(store: store))
        try await shot("36", ListeningMaterialDetail(store: store, test: listening))
        try await shot("37", ShortListeningHome(store: store))
        let lessonID = UUID(), listeningID = UUID()
        try store.update { state in
            _ = state.learning.startLesson(id: lessonID, at: .now)
            _ = state.learning.startListeningTest(listening, id: listeningID, at: .now)
        }
        try await shot("38", LessonFlow(store: store, runID: lessonID))
        try await shot("40", ListeningPractice(store: store, runID: listeningID))
        let question = try XCTUnwrap(listening.material.questions.first)
        let attempt = LearningAttempt(id: UUID(), runID: listeningID, profileID: store.state.profile.id, origin: .professional,
            mode: .timed, material: listening.material, question: question, answer: nil, correct: false,
            evidence: .independent, assistance: StudyAssistance(), startedAt: .now, submittedAt: .now)
        try store.update { state in
            state.learning.attempts.append(attempt)
            state.learning.listeningRuns[0].attemptIDs = [attempt.id]
            state.learning.listeningRuns[0].submittedAt = .now
        }
        try await shot("41", ListeningResults(store: store, runID: listeningID))
        try await shot("42", ListeningAnalysis(store: store, attempt: attempt))
        try await shot("43", LearningActivityDetail(store: store, activity: StudyActivity(id: lessonID, kind: .lesson, title: LearningCatalog.lessonTitle, detail: "听力练习")))
        let task = try XCTUnwrap(WritingCatalog.tasks.first)
        let chartTask = try XCTUnwrap(WritingCatalog.tasks.first { $0.id == "br-wp-core-ac1-bar-transport-modes" })
        try FavoriteUseCases.save([.writingModel(task), .writingModel(chartTask)], in: store)
        try await shot("81", FavoriteDetail(store: store, item: .writingModel(task)))
        try await shot("81-chart", FavoriteDetail(store: store, item: .writingModel(chartTask)))
        let firstPart = try XCTUnwrap(SpeakingCatalog.part1Tasks.first)
        let longTurn = try XCTUnwrap(SpeakingCatalog.part2Tasks.first)
        let discussion = try XCTUnwrap(SpeakingCatalog.part3Tasks.first)
        try FavoriteUseCases.save([firstPart, longTurn, discussion].map { .speakingModel($0.cue, kind: $0.kind) }, in: store)
        try await shot("82", FavoriteDetail(store: store, item: .speakingModel(firstPart.cue, kind: firstPart.kind)))
        try await shot("82-long", FavoriteDetail(store: store, item: .speakingModel(longTurn.cue, kind: longTurn.kind)))
        try await shot("82-discussion", FavoriteDetail(store: store, item: .speakingModel(discussion.cue, kind: discussion.kind)))
        try await shot("44", WritingTestsHome(store: store))
        try await shot("45", WritingTaskDetail(store: store, task: task))
        let writingID = try WritingUseCases.open(task, in: store)
        try await shot("46", WritingSession(store: store, id: writingID))
        try WritingUseCases.save(WritingInput(essay: "Public libraries give residents a quiet place to study."), id: writingID, editedAt: .now, in: store)
        let written = try WritingUseCases.submit(id: writingID, in: store)
        try await shot("47", WritingResultView(store: store, attemptID: written.id))
        let speaking = try XCTUnwrap(SpeakingCatalog.part1Tasks.first)
        try await shot("48", SpeakingTestsHome(store: store))
        try await shot("49", ShortSpeakingHome(store: store))
        try await shot("50", SpeakingTaskDetail(store: store, task: speaking))
        try await shot("51", SpeakingHome(store: store, cue: speaking.cue, context: SpeakingTaskContext(kind: speaking.kind, entry: .test)))
        // Render the recording controls with the microphone idle for the design catalogue.
        let cueCard = try XCTUnwrap(SpeakingCatalog.part2Tasks.first)
        try await shot("52", SpeakingHome(store: store, cue: cueCard.cue).recordingPage)
        let speakingJournal = try SpeakingUseCases.beginRecording(cue: speaking.cue, mode: .study, previousAttemptID: nil, in: store)
        let speakingAudio = try SpeakingMediaStore(mediaDirectory: store.mediaDirectory).stagingURL(for: speakingJournal)
        try FileManager.default.copyItem(at: sampleAudio(), to: speakingAudio)
        let spoken = try SpeakingUseCases.finalizeRecording(speakingJournal.id, interruption: nil, in: store)
        try await shot("53", SpeakingResponseView(store: store, attemptID: spoken.id))
        let config = try PersonalProviderConfiguration(name: "本地演示", baseAddress: "https://example.invalid/v1",
                                                        model: "preview", retention: "仅用于界面预览", monthlyReminder: nil)
        let input = SpeakingAssessmentInput(jobID: UUID(), attemptID: spoken.id, cue: spoken.cue, transcriptRevisionID: UUID(), transcript: "I usually read on weekends.")
        let consent = SpeakingConsent(profileID: spoken.profileID, bindingID: UUID(), configuration: config, input: input, showResubmissionNotice: false, showBudgetNotice: false)
        try await shot("54", AddStudyExpression(store: store, sourceTitle: spoken.cue.title, sourceID: spoken.id))
        try await shot("67", ProviderConnectionConfirmation(configuration: config, confirm: {}))
        try await shot("55", SpeakingConsentSheet(consent: consent, onConfirm: {}))
        try await shot("57", MolaScreen(title: "阅读作答", section: .reading) {
            TestSubmissionConfirmation(message: "本场试卷还有未作答的题目，提交后可查看解析。", submit: {}, resume: {})
        })
        try await shot("58", DataManagementView(store: store))
        try await shot("59", ResourceStorageView(store: store))
        try await shot("60", LearningSourcesView())
        try await shot("61", ResourceLibraryView(store: store))
        try await shot("62", ResourceImportView(store: store) { _, _ in })
        let textURL = directory.appendingPathComponent("Library hours.txt")
        try Data("The timetable changes in September.\n\nThe library will stay open until eight on Thursday evenings, giving students more time to use the reading room.".utf8).write(to: textURL)
        let textDraft = try ResourceFiles.prepare(selected: textURL, additionalTranscript: nil, mediaDirectory: store.mediaDirectory)
        let text = try await ResourceUseCases.confirmImport(textDraft, title: "Library hours", source: ResourceSource(),
                                                            transcriptSource: nil, profile: .init(store), in: store)
        try await shot("63", ResourceDetailView(store: store, resourceID: text.id))
        try await shot("64", CourseListeningMaterialView(store: store, material: LearningCatalog.primary))
        let audioDraft = try ResourceFiles.prepare(selected: sampleAudio(), additionalTranscript: nil, mediaDirectory: store.mediaDirectory)
        let audio = try await ResourceUseCases.confirmImport(audioDraft, title: "The new schedule", source: ResourceSource(),
                                                            transcriptSource: nil, profile: .init(store), in: store)
        _ = try ResourceUseCases.saveTranscript(for: audio.id, basedOn: nil, text: "The schedule changes in September.", segments: [], in: store)
        try await shot("65", AudioWorkbenchView(store: store, resource: audio))
        try await shot("66", AISettingsView(store: store))
        try await shot("80", ArchiveOpeningView(failed: true, retry: {}))
    }
    func testAccountAndConditionalScreens() async throws {
        let transport = URLSessionConfiguration.ephemeral
        transport.protocolClasses = [GalleryService.self]
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:18462"))
        let config = try XCTUnwrap(ManagedConfiguration(baseURL: url, allowsLoopback: true))
        let workspace = ManagedWorkspace(configuration: config, session: URLSession(configuration: transport))
        await workspace.open(personal: store)
        try await shot("69", MolaScreen(title: "账号验证", section: .account) { ManagedLocalSignInForm(workplace: workspace) })
        await workspace.signInLocally(subject: "gallery", key: "local-fixture")
        let cloud = try XCTUnwrap(workspace.cloudStore)
        let client = try XCTUnwrap(workspace.accountClient)
        let binding = try XCTUnwrap(workspace.binding)
        try await shot("68", ManagedAccountView(workplace: workspace, personal: store))
        try await shot("70", ManagedSyncStatusView(workplace: workspace, personal: store, store: cloud))
        let version = ManagedRemoteRecord(seq: 1, entityType: "writingDraft", entityID: UUID(), serverRevision: 2,
            schemaVersion: 1, kind: "upsert", payload: .object(["text": .string("Public libraries need quiet study rooms."),
                "branches": .array([.object(["revisionID": .string(UUID().uuidString), "text": .string("Public libraries also need meeting rooms.")])])]))
        let conflicts = try StudyStore(repository: SwiftDataStudyRepository(url: directory.appendingPathComponent("Conflict.store")),
                                       files: StudyMediaFiles(root: directory.appendingPathComponent("Conflict"), cacheDirectory: directory.appendingPathComponent("ConflictCache")))
        try conflicts.update { state in
            var archive = ManagedSyncArchive(accountID: state.profile.id)
            archive.baseline[version.key] = version
            state.managedSync = archive
        }
        try await shot("71", ManagedConflictsView(store: conflicts, workplace: workspace))
        let cue = try XCTUnwrap(SpeakingCatalog.part1Tasks.first).cue
        let cloudRecording = try SpeakingUseCases.beginRecording(cue: cue, mode: .study, previousAttemptID: nil, in: cloud)
        let stagedAudio = try SpeakingMediaStore(mediaDirectory: cloud.mediaDirectory).stagingURL(for: cloudRecording)
        try FileManager.default.copyItem(at: sampleAudio(), to: stagedAudio)
        _ = try SpeakingUseCases.finalizeRecording(cloudRecording.id, interruption: nil, in: cloud)
        try await shot("72", ManagedMediaView(workplace: workspace, store: cloud))
        try await shot("73", PersonalRecoveryView(personal: store, workplace: workspace))
        let task = try XCTUnwrap(WritingCatalog.tasks.first)
        let id = try WritingUseCases.open(task, in: store)
        try WritingUseCases.save(WritingInput(essay: "Public study rooms give every reader a quiet place."), id: id, editedAt: .now, in: store)
        let attempt = try WritingUseCases.submit(id: id, in: store)
        try await shot("74", ManagedAssessmentView(client: client, draft: ManagedAssessmentDraft(writing: attempt)).environment(\.managedWorkspace, workspace).environment(\.scenePhase, .active))
        try await shot("75", ManagedUsageView(client: client))
        let commerce = CommerceStore(client: client, archive: cloud, readUnfinished: { [] })
        await commerce.reload()
        try await shot("76", CommerceHome(store: commerce))
        try await shot("77", ManagedAccountDataView(workplace: workspace, store: cloud, personal: store))
        try await shot("78", ManagedCloudRecordsView(workplace: workspace, binding: binding))
        try await shot("79", ManagedDeletionReceiptView(workplace: workspace, receipt: "preview-receipt"))
        await workspace.signOut()
        try AppServices.removeManagedStudyStore(accountID: binding.accountID, origin: url)
    }

}

/// A URLSession-local display fixture. Every request stays in this test process.
private final class GalleryService: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let account = "ED4132C1-71D6-4190-8C11-82612DCBB8B0"
        let object: [String: Any]
        switch url.path {
        case "/v1/capabilities":
            object = ["apiVersion": 1, "environment": "fixture", "identity": true, "sync": true,
                      "media": true, "assessment": true, "commerce": false, "packs": false, "developerSignIn": true, "cloudRecordRemoval": true]
        case "/v1/auth/local":
            object = ["accountID": account, "authEpoch": 1, "sessionID": UUID().uuidString,
                      "accessToken": "fixture", "refreshToken": "fixture", "accessExpiresAt": "2099-01-01T00:00:00Z",
                      "authenticatedAt": "2026-12-03T00:00:00Z"]
        case "/v1/me": object = ["accountID": account]
        case "/v1/sync/snapshots":
            object = ["snapshotID": "73191FFB-F493-4D8A-A84E-3D28B94B49BB", "accountID": account, "syncEpoch": 1,
                      "highWatermark": 0, "cursor": "gallery"]
        case "/v1/sync/snapshots/73191ffb-f493-4d8a-a84e-3d28b94b49bb":
            object = ["records": [], "hasMore": false]
        case "/v1/sync/pull":
            object = ["accountID": account, "syncEpoch": 1, "changes": [], "nextCursor": "gallery", "hasMore": false, "highWatermark": 0]
        case "/v1/usage":
            object = ["available": 8, "reserved": 0, "used": 2, "sources": [["sourceKind": "starter", "available": 8, "reserved": 0, "used": 2]], "entries": []]
        case "/v1/assessment-options":
            object = ["available": true, "options": [["taskKind": "writing", "mode": "textOnly", "recipientID": "fixture",
                "recipientName": "本机示例服务", "purpose": "作文反馈", "routingFingerprint": "fixture", "fields": ["prompt", "text"], "mediaKinds": [],
                "retention": ["localInputHours": 24, "recipient": "本机界面样本"], "policyVersion": 1, "rubricVersion": 1,
                "promptVersion": 1, "serviceKind": "writing", "units": 1, "maxTextBytes": 12000, "maxPromptBytes": 12000]]]
        case "/v1/assessment-jobs": object = ["items": []]
        case "/v1/commerce/catalog":
            object = ["enabled": true, "environment": "Xcode", "products": [
                ["id": "test.mola.plus.month", "plan": "monthly", "includedCredits": 30, "policyVersion": 1],
                ["id": "test.mola.plus.year", "plan": "annual", "includedCredits": 30, "policyVersion": 1],
                ["id": "test.mola.ai.pack", "plan": "credits", "includedCredits": 10, "policyVersion": 1]
            ]]
        case "/v1/entitlements": object = ["status": "none"]
        case "/v1/account-deletions/preview-receipt": object = ["status": "completed", "appleRevocationPending": false]
        case "/v1/me/cloud-records": object = ["records": [["entityType": "expression", "entityID": UUID().uuidString, "title": "on the same page"]]]
        default: object = [:]
        }
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type":"application/json"]),
              let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
