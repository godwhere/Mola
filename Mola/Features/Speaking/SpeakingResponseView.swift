import AVFoundation
import SwiftUI

struct SpeakingActivityDetail: View {
    let store: StudyStore
    let activity: StudyActivity

    var body: some View {
        SpeakingResponseView(store: store, attemptID: activity.id)
    }
}

struct SpeakingResponseView: View {
    let store: StudyStore
    let attemptID: UUID
    let finishLearning: (() -> Void)?

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.managedWorkspace) private var managedWorkspace
    @State private var player = SpeakingAudioPlayer()
    @State private var loadedAttemptID: UUID?
    @State private var assessor: SpeakingAssessmentModel
    @State private var selectedPrevious = false
    @State private var playbackProblem: String?
    @State private var recordingDownload: Task<Void, Never>?
    @State private var downloadProblem: String?
    @State private var personalFeedbackEnabled = false
    @State private var editProblem: String?
    @State private var savedMessage: String?
    @State private var revisionDrafts: [UUID: String] = [:]
    @State private var reviewDrafts: [UUID: String] = [:]
    @State private var consent: SpeakingConsent?
    @State private var expressionAttempt: SpeakingAttempt?
    @State private var position: TimeInterval = 0

    init(store: StudyStore, attemptID: UUID, finishLearning: (() -> Void)? = nil) {
        self.store = store
        self.attemptID = attemptID
        self.finishLearning = finishLearning
        _assessor = State(initialValue: SpeakingAssessmentModel(store: store))
    }

    var body: some View {
        if let attempt = store.state.speaking.attempts.first(where: { $0.id == attemptID }) {
            let previous = previousAttempt(before: attempt)
            let selected = selectedPrevious ? (previous ?? attempt) : attempt
            MolaScreen(title: selected.entry == .learning ? "回听与表达" : "回听这次回答",
                       subtitle: "\(selected.cue.title) · \(selected.context == nil ? selected.mode.title : selected.entry.title)", section: .speaking) {
                if previous != nil {
                    Picker("对比录音", selection: $selectedPrevious) {
                        Text("本次回答").tag(false)
                        Text("上次回答").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: selectedPrevious) { _, _ in
                        recordingDownload?.cancel()
                        downloadProblem = nil
                        editProblem = nil
                        savedMessage = nil
                    }
                }
                playbackCard(selected)
                if selected.interruption != nil || selected.isPartialQuestionSet {
                    incompleteCard(selected)
                }
                if selected.entry != .test || selected.isCompletedTest {
                    SpeakingModelResponseCard(store: store, cue: selected.cue, kind: selected.taskKind, placement: .playback)
                }
                if let notes = selected.preparationNotes {
                    MolaCard {
                        DisclosureGroup("答前关键词") { Text(notes).textSelection(.enabled) }
                            .font(.subheadline)
                    }
                }
                if selected.entry == .learning {
                    shortFeedback(selected)
                } else {
                    if selected.taskKind.isQuestionSet {
                        MolaCard {
                            DisclosureGroup("本组题目") {
                                ForEach(Array(selected.cue.points.enumerated()), id: \.offset) { index, question in
                                    Text("\(index + 1). \(question)")
                                        .font(.subheadline)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.vertical, 4)
                                }
                            }
                            .tint(MolaTheme.link)
                        }
                    }
                    transcriptCard(selected)
                }
                selfReviewCard(selected)
                if selected.taskKind == .part3, selected.interruption == nil,
                   !selected.isPartialQuestionSet, let followUps = selected.cue.followUpQuestions,
                   !followUps.isEmpty {
                    followUpPracticeCard(followUps, cue: selected.cue)
                }
                if selected.entry != .learning && selected.taskKind != .part3 {
                    assessmentCard(selected)
                    if let revision = store.state.speaking.transcriptRevisions.last(where: { $0.attemptID == selected.id }) {
                        ManagedAssessmentLink(draft: ManagedAssessmentDraft(speaking: selected, revision: revision))
                    }
                }

                if let issue = editProblem ?? assessor.errorMessage {
                    Text(issue)
                        .font(.footnote)
                        .foregroundStyle(MolaTheme.error)
                } else if let savedMessage {
                    Label(savedMessage, systemImage: "checkmark.circle")
                        .font(.footnote)
                        .foregroundStyle(MolaTheme.link)
                }
                if assessor.canRetryLocalSave {
                    MolaSecondaryButton("重试本机保存", action: assessor.retryLocalSave)
                }

                nextActions(selected)
                MolaSecondaryButton("收藏表达", icon: "bookmark") {
                    expressionAttempt = selected
                }
            }
            .safeAreaInset(edge: .bottom) {
                if attempt.entry == .learning, let finishLearning {
                    MolaButton("完成本次学习", icon: "checkmark", action: finishLearning)
                        .accessibilityIdentifier("shortSpeaking.finish")
                        .frame(maxWidth: 520)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                        .background(MolaTheme.background)
                }
            }
            .task(id: selected.id) {
                loadPlayback(selected)
                assessor.recoverPreviousRequests()
            }
            .task(id: player.isPlaying) {
                while player.isPlaying && !Task.isCancelled {
                    position = player.position
                    do {
                        try await Task.sleep(for: .milliseconds(170))
                    } catch {
                        return
                    }
                }
                position = player.position
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
                .receive(on: DispatchQueue.main)) { notification in
                if let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                   AVAudioSession.InterruptionType(rawValue: type) == .began {
                    player.pause()
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background {
                    player.pause()
                    assessor.cancel()
                    recordingDownload?.cancel()
                }
            }
            .onDisappear {
                player.close()
                loadedAttemptID = nil
                assessor.cancel()
                recordingDownload?.cancel()
            }
            .onAppear {
                loadPlayback(selected)
                loadAIAvailability()
            }
            .sheet(item: $consent) { pending in
                SpeakingConsentSheet(consent: pending) {
                    consent = nil
                    assessor.start(pending)
                }
            }
            .sheet(item: $expressionAttempt) { attempt in
                AddStudyExpression(store: store, sourceTitle: attempt.cue.title, sourceID: attempt.id) {
                    savedMessage = "已保存到收藏"
                    editProblem = nil
                }
            }
        } else {
            MolaScreen(title: "回听这次回答", section: .speaking) {
                ContentUnavailableView("找不到这次回答", systemImage: "waveform.slash")
            }
        }
    }

    private func previousAttempt(before attempt: SpeakingAttempt) -> SpeakingAttempt? {
        let attempts = store.state.speaking.attempts
        if let previousID = attempt.previousAttemptID, let previous = attempts.first(where: { $0.id == previousID }) {
            return previous
        }
        return attempts.last {
            $0.id != attempt.id && $0.cue.id == attempt.cue.id && $0.cue.version == attempt.cue.version &&
            $0.entry == attempt.entry &&
            $0.profileID == attempt.profileID && $0.date < attempt.date
        }
    }

    private func playbackCard(_ attempt: SpeakingAttempt) -> some View {
        MolaCard {
            HStack(spacing: 11) {
                Button {
                    do {
                        try player.toggle()
                    } catch {
                        playbackProblem = error.localizedDescription
                    }
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.headline)
                        .frame(width: 48, height: 48)
                        .foregroundStyle(MolaTheme.ink)
                        .background(MolaTheme.lime, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(player.duration == 0)
                .accessibilityLabel(player.isPlaying ? "暂停回放" : "回放录音")
                .accessibilityIdentifier("speaking.playRecording")
                VStack(alignment: .leading, spacing: 3) {
                    Text(SpeakingUseCases.clockText(attempt.duration))
                        .font(.title2.bold().monospacedDigit())
                        .accessibilityLabel("录音共 \(Int(attempt.duration)) 秒")
                    Text(attempt.date, format: .dateTime.month().day().hour().minute())
                        .font(.footnote)
                        .foregroundStyle(MolaTheme.muted)
                    if attempt.interruption == nil && !attempt.isPartialQuestionSet {
                        Text(attempt.summaryLabel)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(MolaTheme.link)
                    }
                }
                Spacer()
                Image(systemName: "waveform")
                    .font(.title2)
                    .foregroundStyle(MolaTheme.link)
                    .accessibilityHidden(true)
            }
            if let (asset, client) = cloudRecordingDownload(attempt) {
                if recordingDownload != nil {
                    ProgressView("正在下载录音")
                } else {
                    MolaSecondaryButton(downloadProblem == nil ? "下载云端录音" : "重试下载录音", icon: "arrow.down.circle") {
                        downloadRecording(attempt, asset: asset, client: client)
                    }
                    .accessibilityIdentifier("speaking.downloadCloudRecording")
                }
                LearningInlineIssue(error: downloadProblem)
            } else if let downloadProblem {
                LearningInlineIssue(error: downloadProblem)
            } else if let playbackProblem {
                let deleted = ManagedMedia.cloudDeleted(ManagedMedia.recording(attempt), in: store)
                Text(deleted ? "云端原件已删除。" : playbackProblem).font(.footnote).foregroundStyle(MolaTheme.muted)
            } else if player.duration > 0 {
                Slider(value: Binding(
                    get: { min(position, player.duration) },
                    set: { seconds in
                        position = seconds
                        player.seek(to: seconds)
                    }
                ), in: 0...player.duration)
                .tint(MolaTheme.link)
                .accessibilityLabel("回放进度")
                .accessibilityValue(SpeakingUseCases.clockText(position))
                if let markers = attempt.questionMarkers, markers.count > 1 {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(markers) { mark in
                            Button {
                                position = min(mark.offset, player.duration)
                                player.seek(to: position)
                            } label: {
                                MolaRow("跳到第 \(mark.index + 1) 问", icon: "arrow.right.to.line",
                                        detail: SpeakingUseCases.clockText(mark.offset), showsChevron: false)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func incompleteCard(_ attempt: SpeakingAttempt) -> some View {
        MolaCard(tint: MolaTheme.peach) {
            Label(attempt.interruption != nil ? "中断片段" : "问答组未完成", systemImage: "exclamationmark.circle")
                .font(.headline)
                .foregroundStyle(MolaTheme.warning)
            if let interruption = attempt.interruption {
                Text(interruption.description).font(.subheadline)
            } else {
                Text("已保存本组录下的回答，可回听后再试。").font(.subheadline)
            }
        }
    }

    @ViewBuilder
    private func shortFeedback(_ attempt: SpeakingAttempt) -> some View {
        if let task = SpeakingCatalog.shortTask(matching: attempt.cue) {
            MolaCard(tint: MolaTheme.pale) {
                Text("下次可以这样说").font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(task.tips) { tip in
                    let scheduled = isScheduled(tip, for: attempt)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(tip.text).font(.subheadline.bold())
                        Text(tip.meaning).font(.footnote).foregroundStyle(MolaTheme.muted)
                        Text(tip.example).font(.subheadline)
                        MolaSecondaryButton(scheduled ? "已收藏表达" : "收藏表达", icon: scheduled ? "checkmark" : "bookmark") {
                            do {
                                try saveStudyExpression(in: store, text: tip.text, note: tip.reviewNote, sourceTitle: attempt.cue.title, sourceActivityID: attempt.id)
                                editProblem = nil
                            } catch {
                                editProblem = error.localizedDescription
                            }
                        }
                        .disabled(scheduled)
                    }
                }
            }
            .accessibilityIdentifier("shortSpeaking.expressionTips")
        }
    }

    private func isScheduled(_ tip: SpeakingExpressionTip, for attempt: SpeakingAttempt) -> Bool {
        store.state.learning.expressions.contains { expression in
            expression.sourceActivityID == attempt.id && expression.text.caseInsensitiveCompare(tip.text) == .orderedSame
        }
    }

    @ViewBuilder
    private func nextActions(_ attempt: SpeakingAttempt) -> some View {
        let repeatContext = attempt.context.map {
            SpeakingTaskContext(kind: $0.kind, entry: $0.entry == .learning ? .learning : .practice)
        }
        NavigationLink {
            SpeakingHome(store: store, cue: attempt.cue, previousAttemptID: attempt.id,
                         context: repeatContext, finishLearning: finishLearning)
        } label: {
            MolaActionLabel(attempt.entry == .test ? "按建议重录（辅助练习）" : "按建议重新录音", icon: "mic")
        }
        .buttonStyle(MolaActionStyle(prominent: attempt.entry != .learning || finishLearning == nil))
        if attempt.entry == .test {
            NavigationLink {
                SpeakingHome(store: store, cue: attempt.cue, previousAttemptID: attempt.id, context: attempt.context)
            } label: {
                MolaActionLabel("用同题再测", icon: "arrow.clockwise")
            }
            .buttonStyle(MolaActionStyle(prominent: false))
            NavigationLink {
                ShortSpeakingHome(store: store)
            } label: {
                MolaRow("去练短口语", icon: "mic")
            }
            .buttonStyle(.plain)
        }
    }

    private func transcriptCard(_ attempt: SpeakingAttempt) -> some View {
        let revisions = store.state.speaking.transcriptRevisions.filter { $0.attemptID == attempt.id }
        let latest = revisions.last
        return MolaCard {
            Text(latest?.origin.title ?? "整理回答文本")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if latest == nil {
                Text("可边回听边记录。保存后可用于文字反馈。")
                    .font(.footnote)
                    .foregroundStyle(MolaTheme.muted)
            }
            SpeakingTextEditor(
                text: textBinding(in: $revisionDrafts, key: attempt.id, fallback: latest?.text ?? ""),
                prompt: "填写这次回答的文字内容"
            )
            MolaSecondaryButton("保存文本版本") {
                do {
                    try SpeakingUseCases.saveTranscript(revisionDrafts[attempt.id] ?? latest?.text ?? "", attemptID: attempt.id, in: store)
                    revisionDrafts[attempt.id] = nil
                    savedMessage = "文本已保存"
                    editProblem = nil
                } catch {
                    editProblem = error.localizedDescription
                }
            }
            if revisions.count > 1 {
                DisclosureGroup("早期文本版本") {
                    ForEach(Array(revisions.dropLast().reversed())) { revision in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(revision.origin.title).font(.footnote.weight(.semibold))
                            Text(revision.text).font(.subheadline).textSelection(.enabled)
                            if attempt.taskKind != .part3 {
                                ManagedAssessmentLink(draft: ManagedAssessmentDraft(speaking: attempt, revision: revision),
                                                      isEarlierVersion: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 6)
                    }
                }
                .font(.subheadline)
                .tint(MolaTheme.link)
            }
        }
    }

    private func selfReviewCard(_ attempt: SpeakingAttempt) -> some View {
        let saved = store.state.speaking.selfReviews[attempt.id]?.note ?? ""
        return MolaCard(tint: MolaTheme.pale) {
            Text("下一次，试着多说一点")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(attempt.taskKind == .part3
                 ? "回听每问：是否解释观点、比较不同角度，并给出具体理由或例子？区分事实与推测。"
                 : attempt.taskKind == .part1
                 ? "回听每问开头。先确认有没有回应题目，再看是否给了一个具体细节。"
                 : "回听一个停顿或不够清楚的句子。想想重录时能补充哪个具体例子。")
                .font(.subheadline)
            SpeakingTextEditor(text: textBinding(in: $reviewDrafts, key: attempt.id, fallback: saved),
                               prompt: "记下想在重录里改进的地方", minimumHeight: 70)
            MolaSecondaryButton("保存自评") {
                do {
                    try SpeakingUseCases.saveSelfReview(reviewDrafts[attempt.id] ?? saved, attemptID: attempt.id, in: store)
                    reviewDrafts[attempt.id] = nil
                    savedMessage = "自评已保存"
                    editProblem = nil
                } catch {
                    editProblem = error.localizedDescription
                }
            }
        }
    }

    private func followUpPracticeCard(_ questions: [SpeakingFollowUpQuestion], cue: SpeakingCue) -> some View {
        let formal = SpeakingTaskContext(kind: .part3, entry: .test)
        let samples = store.state.speaking.hasUnfinishedAnswer(for: cue, context: formal)
            ? nil : SpeakingModelResponseCatalog.response(for: cue)?.followUpSections
        return MolaCard {
            DisclosureGroup("延伸自练 · \(questions.count) 个追问") {
                Text("完成本组回答后，可以换个角度继续口头练习。这些追问不计入本次测试题数和用时。")
                    .font(.footnote)
                    .foregroundStyle(MolaTheme.muted)
                ForEach(Array(questions.enumerated()), id: \.offset) { index, question in
                    VStack(alignment: .leading, spacing: 8) {
                        Text("对应第 \(question.questionIndices.map { String($0 + 1) }.joined(separator: "、")) 问")
                            .font(.caption)
                            .foregroundStyle(MolaTheme.muted)
                        Text(question.themeTitle).font(.subheadline.weight(.semibold))
                        Text(question.prompt).font(.body).textSelection(.enabled)
                        if let sample = samples?.first(where: { $0.question == question.prompt }) {
                            DisclosureGroup("追问参考回答") {
                                Text(sample.answer)
                                    .font(.system(.body, design: .serif))
                                    .lineSpacing(4)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                                    .accessibilityIdentifier("speaking.followUp.answer.\(index + 1)")
                            }
                            .font(.subheadline.weight(.semibold))
                            .accessibilityIdentifier("speaking.followUp.toggle.\(index + 1)")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
                }
            }
            .tint(MolaTheme.link)
        }
        .accessibilityIdentifier("speaking.followUpPractice")
    }

    private func assessmentCard(_ attempt: SpeakingAttempt) -> some View {
        let jobs = store.state.speaking.assessments.filter { $0.attemptID == attempt.id }
        return MolaCard {
            Text("AI 文本反馈")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text("可查看表达组织、词汇和语法建议。发音未评估。")
                .font(.footnote)
                .foregroundStyle(MolaTheme.muted)
            if let latest = jobs.last {
                assessmentStatus(latest)
            }
            if jobs.count > 1 {
                DisclosureGroup("历史反馈") {
                    ForEach(Array(jobs.dropLast().reversed())) { job in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(job.createdAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(MolaTheme.muted)
                            assessmentStatus(job)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 6)
                    }
                }
                .font(.subheadline)
                .tint(MolaTheme.link)
            }
            if assessor.activeJobID == jobs.last?.id && assessor.activeJobID != nil {
                MolaSecondaryButton("取消等待", action: assessor.cancel)
            } else if personalFeedbackEnabled {
                MolaSecondaryButton(jobs.isEmpty ? "请求 AI 文本反馈" : "再次请求 AI 文本反馈", icon: "text.bubble") {
                    requestFeedback(attempt)
                }
                .disabled(assessor.activeJobID != nil || assessor.canRetryLocalSave)
            } else {
                NavigationLink {
                    AISettingsView(store: store)
                } label: {
                    MolaRow("个人 AI 未启用", icon: "gear")
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func assessmentStatus(_ job: SpeakingAssessmentJob) -> some View {
        switch job.status {
        case .running:
            ProgressView("正在等待 \(job.providerName) 返回建议")
        case .succeeded(let report):
            Text("\(job.providerName) · \(job.providerModel)")
                .font(.caption)
                .foregroundStyle(MolaTheme.muted)
            if let revision = store.state.speaking.transcriptRevisions.first(where: { $0.id == job.transcriptRevisionID }) {
                Text("\(revision.origin.title) · \(revision.createdAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(MolaTheme.muted)
            }
            if let input = report.usage?.inputTokens, let output = report.usage?.outputTokens {
                Text("服务报告用量 · 输入 \(input) · 输出 \(output) tokens")
                    .font(.caption)
                    .foregroundStyle(MolaTheme.muted)
            }
            ForEach(report.notes.indices, id: \.self) { index in
                let note = report.notes[index]
                VStack(alignment: .leading, spacing: 5) {
                    Text(note.dimension.title).font(.subheadline.bold())
                    Text("“\(note.evidence)”").font(.subheadline).textSelection(.enabled)
                    Text(note.observation).font(.subheadline)
                    Text(note.nextAction).font(.subheadline.weight(.medium)).foregroundStyle(MolaTheme.link)
                }
                .padding(.vertical, 5)
            }
        case .failed(let reason):
            Text(reason.message).font(.subheadline).foregroundStyle(MolaTheme.warning)
        case .outcomeUnknown:
            Text("服务处理结果未知。重新提交前请检查服务用量。")
                .font(.subheadline)
                .foregroundStyle(MolaTheme.warning)
        case .cancelled:
            Text("已取消等待。服务仍可能处理请求并计入用量。")
                .font(.subheadline)
                .foregroundStyle(MolaTheme.muted)
        }
    }

    private func loadPlayback(_ attempt: SpeakingAttempt) {
        guard loadedAttemptID != attempt.id else { return }
        player.close()
        loadedAttemptID = attempt.id
        position = 0
        playbackProblem = nil
        let omitted = store.state.speaking.recordingOmittedFromBackup.contains(attempt.id)
        if store.managedAccountID == nil, omitted {
            playbackProblem = "此备份保留了学习记录，音频未随档案导入。"
            return
        }
        do {
            let url = try SpeakingMediaStore(mediaDirectory: store.mediaDirectory).playbackURL(for: attempt)
            try player.load(url)
        } catch {
            playbackProblem = store.managedAccountID != nil && omitted ? "本机没有这次录音的副本。" : "本机录音暂时无法回放。"
        }
    }

    private func cloudRecordingDownload(_ attempt: SpeakingAttempt) -> (ManagedMedia.Attachment, ManagedClient)? {
        guard managedWorkspace?.selectedStore === store, let client = managedWorkspace?.accountClient else { return nil }
        let asset = ManagedMedia.recording(attempt)
        guard ManagedMedia.cloudReady(asset, in: store), !ManagedMedia.localExists(asset, in: store) else { return nil }
        return (asset, client)
    }

    private func downloadRecording(_ attempt: SpeakingAttempt, asset: ManagedMedia.Attachment, client: ManagedClient) {
        guard recordingDownload == nil else { return }
        downloadProblem = nil
        recordingDownload = Task {
            defer { recordingDownload = nil }
            do {
                try await ManagedMedia.download(asset, client: client, store: store)
                try Task.checkCancellation()
                loadedAttemptID = nil
                loadPlayback(attempt)
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled {
                    downloadProblem = error.localizedDescription
                    if (error as? ManagedError)?.status == 410 { managedWorkspace?.requestSync(pull: true) }
                }
            }
        }
    }

    private func requestFeedback(_ attempt: SpeakingAttempt) {
        editProblem = nil
        savedMessage = nil
        guard let revision = store.state.speaking.transcriptRevisions.last(where: { $0.attemptID == attempt.id }) else {
            editProblem = SpeakingPracticeError.emptyTranscript.localizedDescription
            return
        }
        if let draft = revisionDrafts[attempt.id], draft != revision.text {
            editProblem = "请先保存编辑后的文本。"
            return
        }
        do {
            consent = try assessor.prepareConsent(attempt: attempt, revision: revision)
        } catch {
            editProblem = error.localizedDescription
        }
    }

    private func loadAIAvailability() {
        do {
            personalFeedbackEnabled = try PersonalProviderKeychain.load(profileID: store.state.profile.id)?.isEnabled == true
        } catch {
            personalFeedbackEnabled = false
            if editProblem == nil { editProblem = error.localizedDescription }
        }
    }

    private func textBinding(in drafts: Binding<[UUID: String]>, key: UUID, fallback: String) -> Binding<String> {
        Binding(get: { drafts.wrappedValue[key] ?? fallback }, set: { drafts.wrappedValue[key] = $0 })
    }


}

struct SpeakingConsentSheet: View {
    @Environment(\.dismiss) private var dismiss
    let consent: SpeakingConsent
    let onConfirm: () -> Void

    var body: some View {
        NavigationStack {
            MolaScreen(title: "确认发送文本", subtitle: "用途为本次口语文字反馈", section: .speaking) {
                MolaCard {
                    Text("接收方").font(.headline)
                    Text(consent.configuration.name).font(.subheadline)
                    Text(verbatim: consent.configuration.endpoint.absoluteString)
                        .font(.footnote)
                        .textSelection(.enabled)
                    Text(consent.configuration.retention)
                        .font(.footnote)
                        .foregroundStyle(MolaTheme.muted)
                }
                MolaCard {
                    Text("本次题卡").font(.headline)
                    Text(consent.input.cue.assessmentPrompt).font(.subheadline)
                    Text("本次回答文本").font(.headline)
                    Text(consent.input.transcript).font(.subheadline).textSelection(.enabled)
                    Label("录音保存在本机。", systemImage: "lock")
                        .font(.footnote)
                        .foregroundStyle(MolaTheme.muted)
                }
                if consent.showResubmissionNotice {
                    Text("先前请求可能已经产生用量。这次提交是新的服务请求。")
                        .font(.footnote)
                        .foregroundStyle(MolaTheme.warning)
                }
                if consent.showBudgetNotice {
                    Text("本次将达到或超过你设置的每月请求提醒。")
                        .font(.footnote)
                        .foregroundStyle(MolaTheme.warning)
                }
                MolaButton("同意并发送本次文本", action: onConfirm)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: { dismiss() })
                }
            }
        }
    }
}
