import SwiftUI

struct ListeningPractice: View {
    let store: StudyStore
    let runID: UUID

    @State private var error: String?
    @State private var showTranscript = false
    @State private var remaining: TimeInterval?
    @State private var showSubmitConfirmation = false

    var body: some View {
        Group {
            if let run {
                if run.submittedAt != nil {
                    ListeningResults(store: store, runID: runID)
                } else {
                    ListeningWorksheet(title: run.isTest ? "听力测试作答" : "听力作答",
                                       questions: run.material.questions, answers: run.draftAnswers,
                                       initialIndex: run.questionIndex, player: player(run),
                                       showsConfirmation: showSubmitConfirmation) {
                        questions(run)
                    }
                    .toolbar {
                        if let time = remaining ?? run.remaining(at: .now) {
                            ToolbarItem(placement: .topBarTrailing) {
                                Label(clockLabel(time), systemImage: "timer")
                                    .labelStyle(.titleAndIcon)
                                    .monospacedDigit().font(.subheadline.weight(.semibold))
                                    .foregroundStyle(time <= 15 ? MolaTheme.error : MolaTheme.ink)
                                    .accessibilityLabel("剩余 \(Int(time.rounded(.up))) 秒")
                                    .accessibilityIdentifier("listening.time")
                            }
                        }
                    }
                }
            } else {
                MolaScreen(title: "听力作答", subtitle: nil, section: .listening) {
                    LearningEmptyCard(title: "练习记录不可用", message: "可以从专业练习重新开始。")
                }
            }
        }
        .task(id: runID) { await restoreAndTrack() }
    }

    private var run: ListeningRun? { store.state.learning.listeningRuns.first { $0.id == runID } }

    private func player(_ run: ListeningRun) -> ListeningAudioControls {
        ListeningAudioControls(
            material: run.material, compact: true, strict: run.mode == .timed,
            playbackUsed: run.assistance.playCount > 0,
            segmentPicker: run.mode == .study,
            willPlay: { try apply(.play) },
            willAdjust: { try apply(.adjustPlayback) },
            onPlaybackEnd: handlePlaybackEnd
        )
    }

    @ViewBuilder
    private func questions(_ run: ListeningRun) -> some View {
        let items = run.material.questions
        Text(run.material.title).font(.title3.bold()).foregroundStyle(MolaTheme.ink)
            .accessibilityAddTraits(.isHeader)
        if run.mode == .study {
            Button {
                perform {
                    if !showTranscript { try apply(.viewTranscript) }
                    showTranscript.toggle()
                }
            } label: {
                Label(showTranscript ? "隐藏原文" : "显示本段原文", systemImage: "text.alignleft")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(MolaTheme.link)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)

            if showTranscript {
                MolaCard(tint: MolaTheme.pale) {
                    Text(run.material.transcript)
                        .font(.subheadline)
                        .foregroundStyle(MolaTheme.primaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }

        ForEach(Array(items.enumerated()), id: \.element.id) { index, question in
            LearningAnswerEntry(question: question, number: index + 1, previous: index > 0 ? items[index - 1] : nil,
                                selection: draft(for: question.id), enabled: remaining != 0)
                .id(question.id)
        }

        let count = items.filter { run.draftAnswers[$0.id]?.hasContent != true }.count
        if count > 0, remaining != 0, !showSubmitConfirmation {
            Text("还有 \(count) 题未作答").font(.footnote).foregroundStyle(MolaTheme.muted)
        }
        if run.isTest, run.playbackFinished != true, remaining != 0 {
            Text(run.assistance.playCount > 0 ? "音频播完后可以交卷。" : "先播放音频，再提交答案。")
                .font(.footnote).foregroundStyle(MolaTheme.muted)
        }
        if showSubmitConfirmation, remaining != 0 {
            TestSubmissionConfirmation(
                message: count > 0 ? "还有 \(count) 题未作答。提交后将保留当前答案。" : "提交后可查看解析和定位音频。",
                submit: { submit(allowIncompleteTimedSubmission: true) },
                resume: { showSubmitConfirmation = false }
            )
            .id("listening.confirmation")
        } else {
            MolaButton(remaining == 0 ? "保存已作答内容" : (run.isTest ? "交卷" : "提交本段答案")) {
                if remaining == 0 { submit() } else { showSubmitConfirmation = true }
            }
            .disabled(remaining != 0 && ((run.mode == .study && count > 0) || (run.isTest && run.playbackFinished != true)))
            .accessibilityIdentifier("listening.submit")
        }
        LearningInlineIssue(error: error)
    }

    private func restoreAndTrack() async {
        guard let run, run.submittedAt == nil, let opening = run.remaining(at: .now) else { return }
        if run.isTest && run.playbackFinished == false {
            submit(interruption: .leftDuringPlayback)
            return
        }
        await trackDeadline(opening: opening)
    }

    private func trackDeadline(opening: TimeInterval) async {
        let clock = ContinuousClock()
        let end = clock.now.advanced(by: .seconds(opening))
        while !Task.isCancelled {
            guard let run, run.submittedAt == nil, let wallTime = run.remaining(at: .now) else { return }
            let parts = clock.now.duration(to: end).components
            let monotonicTime = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
            let value = max(0, min(monotonicTime, wallTime))
            if remaining?.rounded(.up) != value.rounded(.up) { remaining = value }
            if value == 0 {
                submit()
                return
            }
            do { try await Task.sleep(for: .milliseconds(250)) }
            catch { return }
        }
    }

    private func draft(for questionID: String) -> Binding<LearningAnswer?> {
        Binding { run?.draftAnswers[questionID] } set: { answer in
            perform {
                guard remaining != 0 else { throw LearningIssue.timedOut }
                try store.update { state in try state.learning.saveListeningDraft(answer, questionID: questionID, runID: runID, at: .now) }
            }
        }
    }

    private func apply(_ action: ListeningAction) throws {
        guard remaining != 0 else { throw LearningIssue.timedOut }
        try store.update { state in try state.learning.applyListeningSupport(action, runID: runID, at: .now) }
    }

    private func handlePlaybackEnd(_ end: ListeningPlaybackEnd) {
        guard let run, run.isTest, run.submittedAt == nil else { return }
        switch end {
        case .finished:
            perform {
                try store.update { state in try state.learning.finishTestPlayback(runID: runID, at: .now) }
            }
        case let .interrupted(reason):
            submit(interruption: reason)
        }
    }

    private func submit(allowIncompleteTimedSubmission: Bool = false, interruption: ListeningInterruption? = nil) {
        perform {
            try ListeningSubmission.submit(
                runID: runID, in: store, monotonicExpired: remaining == 0,
                allowIncompleteTimedSubmission: allowIncompleteTimedSubmission, interruption: interruption
            )
        }
    }

    private func clockLabel(_ time: TimeInterval) -> String {
        let total = Int(time.rounded(.up))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func perform(_ action: () throws -> Void) {
        do { try action(); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

struct ListeningResults: View {
    let store: StudyStore
    let runID: UUID

    var body: some View {
        MolaScreen(title: run?.isTest == true ? "听力测试结果" : "听读解析与错因", subtitle: run?.material.title, section: .listening) {
            if let run {
                let interrupted = run.interruption != nil || run.clockMovedBackward
                MolaCard(tint: interrupted ? MolaTheme.peach : MolaTheme.pale) {
                    VStack(alignment: .leading, spacing: 9) {
                        LearningTag(run.isTest ? (run.materialPreviouslySeen ? "听力复测" : "专项测试") : run.mode.title)
                        Text(interrupted ? "已中断 · 保存了作答" : "答对 \(attempts.filter(\.correct).count) / \(attempts.count) 题")
                            .font(.title2.bold()).foregroundStyle(MolaTheme.primaryText)
                        if run.isTest, let elapsed = durationLabel(run) {
                            Text("用时 \(elapsed) · 已作答 \(attempts.filter { $0.answer?.hasContent == true }.count) 题")
                                .font(.subheadline).foregroundStyle(MolaTheme.muted)
                        }
                        Text(resultMessage(run))
                            .font(.footnote).foregroundStyle(MolaTheme.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                VStack(spacing: 0) {
                    ForEach(Array(attempts.enumerated()), id: \.element.id) { index, attempt in
                        NavigationLink {
                            ListeningAnalysis(store: store, attempt: attempt)
                        } label: {
                            MolaRow(
                                attempt.question.displayPrompt,
                                subtitle: attempt.correct ? attempt.evidence.label : attempt.question.misconception,
                                icon: attempt.correct ? "checkmark.circle" : "lightbulb",
                                detail: "第 \(attempt.question.displayNumber(fallback: index + 1)) 题"
                            )
                        }
                        .buttonStyle(.plain)
                        if index + 1 < attempts.count { Divider().overlay(MolaTheme.line) }
                    }
                }
                if run.isTest, let attempt = attempts.first(where: { !$0.correct && $0.answer?.hasContent == true }) {
                    ShortListeningRecommendation(store: store, attempt: attempt)
                }
                DisclosureGroup("精听与本段原文") {
                    VStack(alignment: .leading, spacing: 12) {
                        ListeningAudioControls(material: run.material, title: "回听整段或选择句段", segmentPicker: true)
                        ForEach(run.material.segments) { segment in
                            Text(segment.text)
                                .font(.subheadline).foregroundStyle(MolaTheme.primaryText)
                        }
                    }
                    .padding(.top, 8)
                }
                .font(.headline).foregroundStyle(MolaTheme.link)
                NavigationLink {
                    if run.isTest {
                        AnyView(ListeningMaterialDetail(store: store, material: run.material))
                    } else {
                        AnyView(ListeningTestsHome(store: store))
                    }
                } label: {
                    MolaActionLabel(run.isTest ? "再测这个题组" : "查看听力测试", icon: "arrow.clockwise")
                }
                .buttonStyle(MolaActionStyle(prominent: false))
            } else {
                LearningEmptyCard(title: "暂时没有这份解析", message: "记录被清除或恢复后，可以进行一次新的练习。")
            }
        }
    }

    private func resultMessage(_ run: ListeningRun) -> String {
        if run.clockMovedBackward { return "检测到系统时间回拨，已保留当时的作答。" }
        if let interruption = run.interruption { return interruption.detail }
        if run.timeExpired && run.isTest && run.playbackFinished != true {
            return "时间已结束。音频未完成播放，已有答案已保存。"
        }
        if run.timeExpired { return "时间已结束，已保留当时的作答。" }
        return "已保存本次答案。点击题目查看定位和解析。"
    }

    private func durationLabel(_ run: ListeningRun) -> String? {
        guard let submitted = run.submittedAt, let limit = run.testRules?.durationSeconds else { return nil }
        let elapsed = max(0, min(Double(limit), submitted.timeIntervalSince(run.startedAt)))
        let seconds = Int(elapsed.rounded(.down))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private var run: ListeningRun? { store.state.learning.listeningRuns.first { $0.id == runID } }
    private var attempts: [LearningAttempt] { store.state.learning.attempts.filter { $0.runID == runID } }
}

struct ListeningAnalysis: View {
    let store: StudyStore
    let attempt: LearningAttempt
    @State private var notice: String?
    @State private var error: String?

    var body: some View {
        MolaScreen(title: "听读解析与错因", subtitle: attempt.material.title, section: .listening) {
            MolaCard(tint: attempt.correct ? MolaTheme.pale : MolaTheme.peach) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(attempt.correct ? "这题答对了" : "这题再听一次")
                        .font(.headline).foregroundStyle(MolaTheme.primaryText)
                    HStack(alignment: .top, spacing: 16) {
                        answer("你的答案", attempt.question.displayAnswer(attempt.answer))
                        answer("正确答案", attempt.question.correctAnswerLabel)
                    }
                    LearningTag(attempt.evidence.label)
                }
            }
            Text(attempt.question.displayPrompt).font(.headline).foregroundStyle(MolaTheme.primaryText)
            if let context = attempt.question.context?.worksheetContext {
                LearningQuestionContextView(context: context)
            }
            if let segment {
                Text("答案在哪里").font(.headline).foregroundStyle(MolaTheme.primaryText)
                MolaCard {
                    Text(segment.text).font(.body).foregroundStyle(MolaTheme.primaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ListeningAudioControls(material: attempt.material, title: "回听定位句", targetSegment: segment)
            }
            Text(attempt.correct ? "为什么选这个答案" : attempt.question.misconception)
                .font(.headline).foregroundStyle(MolaTheme.primaryText)
            Text(attempt.question.explanation).font(.subheadline).foregroundStyle(MolaTheme.muted)
            if attempt.origin == .professional && !attempt.correct {
                ShortListeningRecommendation(store: store, attempt: attempt)
            }
            FavoriteButton(store: store, item: StudyExpression(id: UUID(), text: attempt.question.prompt,
                           note: attempt.question.explanation, sourceTitle: attempt.material.title, sourceActivityID: attempt.runID,
                           createdAt: .now, target: .listeningQuestion(attempt.id)), title: "题目")
            if let segment {
                MolaSecondaryButton("收藏定位句到表达库", icon: "bookmark") {
                    perform("已收藏到表达库") {
                        try saveStudyExpression(
                            in: store, text: segment.text, note: attempt.question.explanation,
                            sourceTitle: attempt.material.title, sourceActivityID: attempt.runID
                        )
                    }
                }
            }
            if let notice { Label(notice, systemImage: "checkmark.circle").font(.footnote).foregroundStyle(MolaTheme.link) }
            LearningInlineIssue(error: error)
        }
    }

    private var segment: ListeningSegment? { attempt.material.segments.first { $0.id == attempt.question.segmentID } }

    private func answer(_ heading: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(heading).font(.caption).foregroundStyle(MolaTheme.muted)
            Text(text).font(.headline).foregroundStyle(MolaTheme.primaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func perform(_ message: String, action: () throws -> Void) {
        do { try action(); notice = message; error = nil }
        catch { self.error = error.localizedDescription; notice = nil }
    }
}

private struct ShortListeningRecommendation: View {
    let store: StudyStore
    let attempt: LearningAttempt

    @State private var runID: UUID?
    @State private var error: String?

    var body: some View {
        if let lesson {
            Button {
                do {
                    var started: UUID?
                    try store.update { state in
                        started = state.learning.startLesson(lesson, at: .now, repeatCompleted: true)
                    }
                    runID = started
                    error = nil
                } catch {
                    self.error = error.localizedDescription
                }
            } label: {
                MolaRow("去短听力练「\(lesson.skill.label)」", subtitle: attempt.question.misconception, icon: "sparkles")
            }
            .buttonStyle(.plain)
            .navigationDestination(item: $runID) { id in
                AnyView(LessonFlow(store: store, runID: id))
            }
            LearningInlineIssue(error: error)
        }
    }

    private var lesson: ListeningLesson? {
        let skill: ListeningSkill = switch attempt.question.id {
        case "workshop-time", "library-arrival", "wetland-return", "wetland-code", "coach-time": .time
        case "library-bring", "workshop-bring", "wetland-path", "wetland-water": .denial
        case "wetland-equipment": .plural
        case "wetland-weather", "library-room", "library-deadline": .paraphrase
        default: .correction
        }
        return LearningCatalog.lessons.first { $0.skill == skill }
    }
}
