import AVFoundation
import Foundation
import Testing
@testable import Mola

@MainActor
struct SpeakingTests {
    @Test func preparationAlwaysClampsToOneMinute() {
        let start = Date(timeIntervalSince1970: 100)
        let preparation = SpeakingPreparation(startedAt: start)
        #expect(preparation.secondsRemaining(at: start.addingTimeInterval(-5)) == 60)
        #expect(preparation.secondsRemaining(at: start.addingTimeInterval(54.4)) == 6)
        #expect(preparation.secondsRemaining(at: start.addingTimeInterval(80)) == 0)
    }

    @Test func authoredCatalogProvidesIndependentLearningAndTestContent() throws {
        let short = SpeakingCatalog.shortTasks
        let imported = try ImportedLearningCatalog.load()
        let importedIDs = Set(imported.speaking.map(\.id))
        let part1 = SpeakingCatalog.part1Tasks.filter { !importedIDs.contains($0.id) }
        let part2 = SpeakingCatalog.part2Tasks.filter { !importedIDs.contains($0.id) }
        let all = short + SpeakingCatalog.part1Tasks + SpeakingCatalog.part2Tasks + SpeakingCatalog.part3Tasks
        #expect(short.count == 3 && short.allSatisfy { $0.cue.points.isEmpty && $0.tips.count == 2 })
        #expect(part1.count == 4 && part1.map(\.questionCount).reduce(0, +) == 13)
        #expect(part2.count == 20 && part2.allSatisfy { $0.cue.points.count == 4 })
        #expect(Set(all.map(\.id)).count == all.count)
        #expect(all.count == 27 + imported.speaking.count)
        #expect(Set(all.map(\.id)).isSuperset(of: importedIDs))
        let prompts = (short + part2).map { $0.cue.prompt } + part1.flatMap { $0.cue.points }
        #expect(Set(prompts).count == prompts.count)
    }

    @Test func groupedSpeakingDistinguishesFullSubmissionEarlyEndAndInterruption() throws {
        let fixture = try SpeakingTestStorage()
        defer { fixture.remove() }
        let store = fixture.store
        let task = try #require(SpeakingCatalog.part1Tasks.first)
        let context = SpeakingTaskContext(kind: .part1, entry: .test)
        let media = SpeakingMediaStore(mediaDirectory: store.mediaDirectory)

        let first = try SpeakingUseCases.beginRecording(cue: task.cue, mode: .study, previousAttemptID: nil,
                                                        in: store, context: context)
        #expect(first.mode == .timed)
        #expect(first.recordingLimit == 120)
        #expect(store.state.speaking.hasUnfinishedTest)
        #expect(throws: SpeakingPracticeError.questionNotReady) {
            try SpeakingUseCases.advanceQuestion(sessionID: first.id, elapsed: 0.4, in: store)
        }
        try SpeakingUseCases.advanceQuestion(sessionID: first.id, elapsed: 1.2, in: store)
        try SpeakingUseCases.advanceQuestion(sessionID: first.id, elapsed: 2.8, in: store)
        try writeAudioFixture(at: media.stagingURL(for: first), duration: 5)
        let submitted = try SpeakingUseCases.finalizeRecording(first.id, interruption: nil, in: store)
        #expect(submitted.questionMarkers?.map(\.index) == [0, 1, 2])
        #expect(submitted.isCompletedTest && submitted.hasValidRecordingMetadata)
        #expect(!store.state.speaking.hasUnfinishedTest)
        #expect(store.state.activity.last?.context == .test)

        let second = try SpeakingUseCases.beginRecording(cue: task.cue, mode: .timed, previousAttemptID: first.id,
                                                         in: store, context: context)
        try writeAudioFixture(at: media.stagingURL(for: second))
        let partial = try SpeakingUseCases.finalizeRecording(second.id, interruption: nil, in: store)
        #expect(partial.isPartialQuestionSet && !partial.isCompletedTest)
        #expect(partial.summaryLabel == "测试未完成")

        let third = try SpeakingUseCases.beginRecording(cue: task.cue, mode: .timed, previousAttemptID: first.id,
                                                        in: store, context: context)
        try SpeakingUseCases.advanceQuestion(sessionID: third.id, elapsed: 1.2, in: store)
        try SpeakingUseCases.advanceQuestion(sessionID: third.id, elapsed: 2.8, in: store)
        try writeAudioFixture(at: media.stagingURL(for: third), duration: 5)
        let interrupted = try SpeakingUseCases.finalizeRecording(third.id, interruption: .background, in: store)
        #expect(interrupted.interruption == .background)
        #expect(!interrupted.isPartialQuestionSet && !interrupted.isCompletedTest)
        #expect(store.state.activity.last?.detail.contains("中断片段") == true)
        #expect(store.state.speaking.attempts.filter(\.isCompletedTest).map(\.id) == [submitted.id])
    }

    @Test func partThreeRecordsAllNineQuestionsWithoutPartTwoPreparationAndRestores() throws {
        let fixture = try SpeakingTestStorage()
        defer { fixture.remove() }
        let store = fixture.store
        #expect(SpeakingCatalog.part3Tasks.count == 122)
        #expect(SpeakingCatalog.part3Tasks.reduce(0) { $0 + $1.questionCount } == 696)
        #expect(SpeakingCatalog.part3Tasks.reduce(0) { $0 + ($1.cue.followUpQuestions?.count ?? 0) } == 218)
        #expect(SpeakingCatalog.part3Tasks.allSatisfy { $0.cue.hasValidFollowUpQuestions })
        let task = try #require(SpeakingCatalog.part3Tasks.first { $0.questionCount == 9 })
        let context = SpeakingTaskContext(kind: .part3, entry: .test)
        let media = SpeakingMediaStore(mediaDirectory: store.mediaDirectory)
        let session = try SpeakingUseCases.beginRecording(cue: task.cue, mode: .study, previousAttemptID: nil,
                                                          in: store, context: context)
        #expect(session.mode == .timed && session.recordingLimit == 300)
        for index in 1..<9 {
            try SpeakingUseCases.advanceQuestion(sessionID: session.id, elapsed: Double(index) * 1.2, in: store)
        }
        let pending = try #require(store.state.speaking.pendingRecording)
        let decoded = try JSONDecoder().decode(SpeakingRecordingSession.self, from: JSONEncoder().encode(pending))
        #expect(decoded.context?.kind == .part3 && decoded.questionMarkers?.count == 9)
        #expect(decoded.cue.followUpQuestions == task.cue.followUpQuestions)
        try writeAudioFixture(at: media.stagingURL(for: pending), duration: 12)
        let result = try SpeakingUseCases.finalizeRecording(session.id, interruption: nil, in: store)
        #expect(result.isCompletedTest && !result.isPartialQuestionSet && result.hasValidRecordingMetadata)
        #expect(result.taskKind == .part3 && result.questionMarkers?.map(\.index) == Array(0..<9))
        let reopened = try StudyStore(repository: fixture.repository, files: fixture.files)
        #expect(reopened.state.speaking.attempts.last?.cue.points == task.cue.points)
        #expect(reopened.state.speaking.attempts.last?.isCompletedTest == true)
        try reopened.state.validateForRestore()
    }

    @Test func supplementaryQuestionsDoNotChangeFormalCountAndOldCuesStillDecode() throws {
        let legacy = Data(#"{"id":"legacy-cue","version":1,"title":"旧题","prompt":"Answer in order.","points":["First?","Second?"]}"#.utf8)
        var cue = try JSONDecoder().decode(SpeakingCue.self, from: legacy)
        #expect(cue.followUpQuestions == nil && cue.hasValidFollowUpQuestions)
        cue.followUpQuestions = [SpeakingFollowUpQuestion(questionIndices: [0, 1], themeTitle: "A different view",
                                                          prompt: "Could there be another explanation?")]
        let task = SpeakingTask(cue: cue, kind: .part3, difficulty: .challenge)
        #expect(task.questionCount == 2 && cue.hasValidFollowUpQuestions)
        cue.followUpQuestions = [SpeakingFollowUpQuestion(questionIndices: [2], themeTitle: "Invalid association",
                                                          prompt: "A follow-up?")]
        #expect(!cue.hasValidFollowUpQuestions)
    }

    @Test func shortTaskKeepsItsDraftAndEnforcesShorterMediaLimitAndReviewSource() throws {
        let fixture = try SpeakingTestStorage()
        defer { fixture.remove() }
        let store = fixture.store
        let task = try #require(SpeakingCatalog.shortTasks.first)
        let tip = try #require(task.tips.first)
        let context = SpeakingTaskContext(kind: .short, entry: .learning)
        try SpeakingUseCases.saveDraft(SpeakingDraft(notes: "First thing · fresh air"), in: store,
                                        cue: task.cue, context: context)
        let reopened = try StudyStore(repository: fixture.repository, files: fixture.files)
        #expect(reopened.state.speaking.hasUnfinishedShortTask)
        #expect(!reopened.state.speaking.hasUnfinishedTest)
        #expect(reopened.state.speaking.draft(for: task.cue, context: context).notes == "First thing · fresh air")

        let journal = try SpeakingUseCases.beginRecording(cue: task.cue, mode: .timed, previousAttemptID: nil,
                                                          in: reopened, context: context)
        #expect(journal.mode == .study && journal.recordingLimit == 40)
        let media = SpeakingMediaStore(mediaDirectory: reopened.mediaDirectory)
        let staging = try media.stagingURL(for: journal)
        try writeAudioFixture(at: staging, duration: 42)
        #expect(throws: SpeakingAudioError.noValidAudio) {
            try SpeakingUseCases.finalizeRecording(journal.id, interruption: nil, in: reopened)
        }
        #expect(reopened.state.activity.isEmpty)
        #expect(reopened.state.speaking.pendingRecording?.id == journal.id)
        try SpeakingUseCases.discardPendingRecording(in: reopened)

        let retry = try SpeakingUseCases.beginRecording(cue: task.cue, mode: .study, previousAttemptID: nil,
                                                        in: reopened, context: context)
        try writeAudioFixture(at: media.stagingURL(for: retry), duration: 20)
        let attempt = try SpeakingUseCases.finalizeRecording(retry.id, interruption: nil, in: reopened)
        #expect(attempt.entry == .learning && attempt.recordingLimit == 40 && attempt.hasValidRecordingMetadata)
        #expect(attempt.preparationNotes == "First thing · fresh air")
        #expect(reopened.state.activity.last?.context == .learning)
        #expect(!reopened.state.speaking.hasUnfinishedShortTask)
        try SpeakingUseCases.scheduleExpression(tip, for: attempt, in: reopened)
        try SpeakingUseCases.scheduleExpression(tip, for: attempt, in: reopened)
        #expect(reopened.state.learning.expressions.map(\.sourceActivityID) == [attempt.id])
        #expect(reopened.state.learning.reviewCards.map(\.originalAttemptID) == [attempt.id])
    }

    @Test func formalPartTwoRequiresPreparationAndOldRecordsStayPractice() throws {
        let fixture = try SpeakingTestStorage()
        defer { fixture.remove() }
        let store = fixture.store
        let cue = SpeakingCue.learningASkill
        let context = SpeakingTaskContext(kind: .part2, entry: .test)
        let start = Date(timeIntervalSince1970: 1_000)
        try SpeakingUseCases.recordCueExposure(cue, entry: .practice, in: store, date: start)
        try SpeakingUseCases.recordCueExposure(cue, entry: .practice, in: store, date: start.addingTimeInterval(1))
        #expect(store.state.speaking.hasSeen(cue))
        #expect(store.state.speaking.exposures?.count == 1)
        try SpeakingUseCases.saveDraft(SpeakingDraft(mode: .timed, preparation: .init(startedAt: start)),
                                        in: store, cue: cue, context: context)
        #expect(store.state.speaking.hasExposure(for: cue, entry: .test))
        #expect(store.state.speaking.exposures?.count == 2)
        #expect(throws: SpeakingPracticeError.preparationNotFinished) {
            try SpeakingUseCases.beginRecording(cue: cue, mode: .timed, previousAttemptID: nil, in: store,
                                                context: context, date: start.addingTimeInterval(59))
        }
        let journal = try SpeakingUseCases.beginRecording(cue: cue, mode: .study, previousAttemptID: nil, in: store,
                                                         context: context, date: start.addingTimeInterval(60))
        #expect(journal.mode == .timed && journal.recordingLimit == 120)

        let old = SpeakingAttempt(id: UUID(), profileID: store.state.profile.id, cue: cue, mode: .timed,
                                  previousAttemptID: nil, date: start, duration: 115, sha256: "fixture", interruption: nil)
        var legacy = SpeakingState()
        legacy.attempts = [old]
        let payload = try JSONEncoder().encode(legacy)
        let decoded = try JSONDecoder().decode(SpeakingState.self, from: payload)
        let restored = try #require(decoded.attempts.first)
        #expect(restored.context == nil && restored.taskKind == .part2)
        #expect(restored.entry == .practice && !restored.isCompletedTest)
        #expect(restored.hasValidRecordingMetadata)
        #expect(decoded.requiredMediaPaths == [old.relativeAudioPath])
    }

    @Test func fileSurvivesInterruptedCommitAndCanBeSavedExactlyOnce() throws {
        let fixture = try SpeakingTestStorage()
        defer { fixture.remove() }
        let store = fixture.store
        let session = try SpeakingUseCases.beginRecording(
            cue: .learningASkill, mode: .timed, previousAttemptID: nil, in: store
        )
        let media = SpeakingMediaStore(mediaDirectory: store.mediaDirectory)
        let staging = try media.stagingURL(for: session)
        try writeAudioFixture(at: staging)
        let original = try Data(contentsOf: staging)

        fixture.repository.failWrites = true
        #expect(throws: SpeakingTestError.disk) {
            try SpeakingUseCases.finalizeRecording(session.id, interruption: nil, in: store)
        }
        let final = store.mediaDirectory.appendingPathComponent(session.finalRelativePath)
        #expect(FileManager.default.fileExists(atPath: final.path))
        #expect(store.state.speaking.pendingRecording?.id == session.id)
        #expect(store.state.activity.isEmpty)

        fixture.repository.failWrites = false
        let reopened = try StudyStore(repository: fixture.repository, files: fixture.files)
        let attempt = try SpeakingUseCases.finalizeRecording(session.id, interruption: .appRestarted, in: reopened)
        let retry = try SpeakingUseCases.finalizeRecording(session.id, interruption: nil, in: reopened)
        #expect(retry == attempt)
        #expect(attempt.interruption == .appRestarted)
        #expect(reopened.state.speaking.pendingRecording == nil)
        #expect(reopened.state.activity.map(\.id) == [session.id])
        #expect(reopened.state.speaking.requiredMediaPaths == [session.finalRelativePath])
        #expect(try Data(contentsOf: media.playbackURL(for: attempt)) == original)

        var backup = reopened.state.speaking
        backup.prepareBackup(includeAudio: false)
        #expect(backup.requiredMediaPaths.isEmpty)
        #expect(backup.recordingOmittedFromBackup == [attempt.id])
        #expect(backup.attempts == [attempt])
    }

    @Test func evaluationUsesOriginalTextRevisionAndDoesNotReturnAfterDeletion() throws {
        let fixture = try SpeakingTestStorage()
        defer { fixture.remove() }
        let store = fixture.store
        let attempt = SpeakingAttempt(id: UUID(), profileID: store.state.profile.id, cue: .learningASkill, mode: .study,
                                      previousAttemptID: nil, date: .now, duration: 8, sha256: "sample", interruption: nil)
        try store.update { $0.speaking.attempts = [attempt] }
        let config = try PersonalProviderConfiguration(name: "Fixture", baseAddress: "https://example.com/v1",
                                                       model: "test-model", retention: "", monthlyReminder: nil)
        let submittedText = "  I learned to cook over the summer.\n"
        try SpeakingUseCases.saveTranscript(submittedText, attemptID: attempt.id, in: store)
        let revision = try #require(store.state.speaking.transcriptRevisions.last)
        let input = SpeakingAssessmentInput(jobID: UUID(), attemptID: attempt.id, cue: attempt.cue,
                                            transcriptRevisionID: revision.id, transcript: revision.text)
        let job = try SpeakingUseCases.beginAssessment(for: input, config: config, in: store)
        try SpeakingUseCases.saveTranscript("I learned to cook with a friend.", attemptID: attempt.id, in: store)
        #expect(store.state.speaking.transcriptRevisions.first?.text == submittedText)
        #expect(store.state.speaking.transcriptRevisions.last?.parentRevisionID == revision.id)

        try SpeakingUseCases.completeAssessment(job, as: .failed(.invalidResponse), in: store)
        #expect(store.state.speaking.assessments.first?.status == .failed(.invalidResponse))
        #expect(store.state.speaking.assessments.first?.transcriptRevisionID == revision.id)

        try store.reset()
        try SpeakingUseCases.completeAssessment(job, as: .outcomeUnknown, in: store)
        #expect(store.state.speaking.assessments.isEmpty)
        #expect(store.state.speaking.attempts.isEmpty)
    }

    @Test func rejectsUnsupportedFeedbackAndNonexistentEvidence() throws {
        let transcript = "My friend showed me how to cook. I practiced every Sunday."
        let valid = """
        {"schemaVersion":1,"notes":[
        {"dimension":"organization","evidence":"My friend showed me","observation":"有过程","nextAction":"解释遇到的困难"},
        {"dimension":"vocabulary","evidence":"I practiced every Sunday","observation":"交代练习频率","nextAction":"说出练习内容"}
        ]}
        """
        #expect(try ChatCompletionsAssessmentProvider.validatedNotes(content: valid, transcript: transcript).count == 2)
        for invalid in [
            valid.replacingOccurrences(of: "I practiced every Sunday", with: "I practiced every day"),
            valid.replacingOccurrences(of: "vocabulary", with: "pronunciation")
        ] {
            #expect(throws: AssessmentTransportError.self) {
                try ChatCompletionsAssessmentProvider.validatedNotes(content: invalid, transcript: transcript)
            }
        }
    }

    @Test func providerEndpointsRequireHTTPSAndBindTheCredentialToTheConfiguredPath() throws {
        for rejected in ["http://example.com/v1", "https://a:b@example.com/v1", "https://example.com/v1?token=abc"] {
            #expect(throws: PersonalProviderError.self) {
                try PersonalProviderConfiguration(name: "Fixture", baseAddress: rejected, model: "stub", retention: "", monthlyReminder: nil)
            }
        }
        let config = try PersonalProviderConfiguration(name: "Fixture", baseAddress: "https://example.com/api/v1",
                                                       model: "stub", retention: "", monthlyReminder: 10)
        #expect(config.endpoint.absoluteString == "https://example.com/api/v1/chat/completions")
    }

    @Test func providerUsesValidatedHTTPSAdapterAndSurfacesRateLimits() async throws {
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [SpeakingAssessmentHTTPStub.self]
        let urlSession = URLSession(configuration: sessionConfiguration)
        defer { urlSession.invalidateAndCancel() }
        let provider = ChatCompletionsAssessmentProvider(transport: PersonalAssessmentTransport(session: urlSession))
        let input = SpeakingAssessmentInput(jobID: UUID(), attemptID: UUID(), cue: .learningASkill,
                                            transcriptRevisionID: UUID(), transcript: "My friend helped. I practiced at home.")
        let accepted = try fixtureCredential(path: "accepted")
        let report = try await provider.assess(input, credential: accepted)
        #expect(report.notes.map(\.dimension) == [.organization, .grammar])
        #expect(report.usage?.inputTokens == 40)

        let throttled = try fixtureCredential(path: "throttled")
        do {
            _ = try await provider.assess(input, credential: throttled)
            Issue.record("Expected a provider rate limit")
        } catch AssessmentTransportError.failed(.rateLimited) {
            // The adapter reports the failure for an explicit retry.
        }
    }

    private func fixtureCredential(path: String) throws -> PersonalProviderCredential {
        let config = try PersonalProviderConfiguration(name: "Fixture", baseAddress: "https://example.invalid/\(path)",
                                                       model: "stub", retention: "", monthlyReminder: nil)
        return PersonalProviderCredential(bindingID: UUID(), configuration: config,
                                          apiKey: "test-only-unused-key", isEnabled: true)
    }

    private func writeAudioFixture(at url: URL, duration: TimeInterval = 0.5) throws {
        let rate = 44_100.0
        let count: AVAudioFrameCount = 22_050
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count))
        buffer.frameLength = count
        let channel = try #require(buffer.floatChannelData?.pointee)
        for index in 0..<Int(count) {
            channel[index] = 0.1 * Float(sin(2 * .pi * 440 * Double(index) / rate))
        }
        let writer = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000
        ])
        let frames = Int(duration * rate)
        for offset in stride(from: 0, to: frames, by: Int(count)) {
            buffer.frameLength = AVAudioFrameCount(min(Int(count), frames - offset))
            try writer.write(from: buffer)
        }
    }
}

private final class SpeakingAssessmentHTTPStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.host() == "example.invalid", url.scheme == "https",
              url.path().hasSuffix("/chat/completions"), request.httpMethod == "POST",
              request.value(forHTTPHeaderField: "Authorization") == "Bearer test-only-unused-key" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let rateLimited = url.path().hasPrefix("/throttled/")
        let contents = """
        {"schemaVersion":1,"notes":[
        {"dimension":"organization","evidence":"My friend helped","observation":"交代了人物","nextAction":"补充对方如何帮助"},
        {"dimension":"grammar","evidence":"I practiced at home","observation":"叙述时态一致","nextAction":"用过去时补充一次练习"}
        ]}
        """
        do {
            let data = try JSONSerialization.data(withJSONObject: [
                "choices": [["message": ["content": contents], "finish_reason": "stop"]],
                "usage": ["prompt_tokens": 40, "completion_tokens": 30]
            ])
            guard let response = HTTPURLResponse(url: url, statusCode: rateLimited ? 429 : 200, httpVersion: "HTTP/1.1",
                                                 headerFields: ["Content-Type": "application/json"]) else {
                throw URLError(.badServerResponse)
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !rateLimited { client?.urlProtocol(self, didLoad: data) }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private enum SpeakingTestError: Error {
    case disk
}

@MainActor
private final class SpeakingTestRepository: StudyRepository {
    var failWrites = false
    private var value = StoredStudy(state: StudyState())

    func load() throws -> StoredStudy { value }

    func save(_ state: StudyState, mediaTransactionID: UUID?) throws {
        if failWrites { throw SpeakingTestError.disk }
        value = StoredStudy(state: state, mediaTransactionID: mediaTransactionID)
    }
}

@MainActor
private struct SpeakingTestStorage {
    let directory: URL
    let repository = SpeakingTestRepository()
    let files: StudyMediaFiles
    let store: StudyStore

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("Mola-Speaking-\(UUID())", isDirectory: true)
        files = try StudyMediaFiles(root: directory, cacheDirectory: directory.appendingPathComponent("Cache"))
        store = try StudyStore(repository: repository, files: files)
    }

    func remove() {
        do {
            try FileManager.default.removeItem(at: directory)
        } catch {
            Issue.record(error)
        }
    }
}
