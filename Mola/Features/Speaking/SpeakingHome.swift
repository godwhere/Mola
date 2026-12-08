import AVFoundation
import SwiftUI

struct SpeakingHome: View {
    let store: StudyStore
    let cue: SpeakingCue
    let previousAttemptID: UUID?
    let context: SpeakingTaskContext?
    let finishLearning: (() -> Void)?

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var model: SpeakingRecordingModel
    @State private var draft: SpeakingDraft
    @State private var initialReplacementCount: Int
    @State private var preparationInstant: ContinuousClock.Instant?
    @State private var draftProblem: String?
    @State private var confirmDiscard = false
    @State private var confirmPartialSubmission = false

    init(
        store: StudyStore, cue: SpeakingCue = .learningASkill, previousAttemptID: UUID? = nil,
        context: SpeakingTaskContext? = nil, finishLearning: (() -> Void)? = nil
    ) {
        self.store = store
        self.cue = cue
        self.previousAttemptID = previousAttemptID
        self.context = context
        self.finishLearning = finishLearning
        _model = State(initialValue: SpeakingRecordingModel(store: store))
        _draft = State(initialValue: store.state.speaking.draft(for: cue, context: context))
        _initialReplacementCount = State(initialValue: store.replacementCount)
    }

    var body: some View {
        ZStack {
            if model.isCapturing {
                recordingPage
            } else {
                preparationPage
            }
        }
        .navigationDestination(item: $model.completedAttemptID) { id in
            SpeakingResponseView(store: store, attemptID: id, finishLearning: finishLearning)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                model.leave(interruption: .background)
                saveDraft()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)) { notice in
            if let type = notice.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
               AVAudioSession.InterruptionType(rawValue: type) == .began {
                model.finish(interruption: .system)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: DispatchQueue.main)) { notice in
            if let type = notice.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
               let reason = AVAudioSession.RouteChangeReason(rawValue: type),
               reason == .oldDeviceUnavailable || reason == .newDeviceAvailable {
                model.finish(interruption: .routeChanged)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification)
            .receive(on: DispatchQueue.main)) { _ in
            model.finish(interruption: .system)
        }
        .onChange(of: model.phase) { old, phase in
            if phase == .recording, old == .requestingPermission {
                preparationInstant = nil
                if context == nil { draft.preparation = nil }
            }
        }
        .onChange(of: model.completedAttemptID) { _, id in
            if completedSelectedTask(id) {
                draft = store.state.speaking.draft(for: cue, context: context)
                preparationInstant = nil
            }
        }
        .onDisappear {
            saveDraft()
            model.leave(interruption: .leftPractice)
        }
        .onAppear {
            guard context != nil, kind != .part2 || entry != .test || draft.preparation != nil else { return }
            do {
                try SpeakingUseCases.recordCueExposure(cue, entry: entry, in: store)
            } catch {
                draftProblem = error.localizedDescription
            }
        }
        .task(id: draft.notes) {
            do {
                try await Task.sleep(for: .milliseconds(350))
                saveDraft()
            } catch is CancellationError {
                // The latest edit schedules its own save.
            } catch {
                draftProblem = error.localizedDescription
            }
        }
        .confirmationDialog("丢弃待恢复录音？", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("丢弃录音", role: .destructive) { model.discardPendingRecording() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("这个片段会从本机删除。")
        }
        .confirmationDialog("结束并保存已有回答？", isPresented: $confirmPartialSubmission, titleVisibility: .visible) {
            Button("保存为未完成测试") { model.finish() }
            Button("继续回答", role: .cancel) {}
        } message: {
            Text("本组还有题目未完成。现有录音会保留，供回听和重练。")
        }
    }

    private var kind: SpeakingTaskKind { context?.kind ?? .part2 }
    private var entry: SpeakingEntry { context?.entry ?? .practice }
    private var recordingMode: SpeakingMode { context?.mode ?? draft.mode }
    private var taskSubtitle: String { "\(kind.title) · \(context == nil ? draft.mode.title : entry.title)" }
    private var preparationTitle: String {
        switch kind {
        case .short: cue.title
        case .part1: "口语短问答"
        case .part2: "口语题卡与准备"
        case .part3: "口语深入讨论"
        }
    }

    private var preparationPage: some View {
        MolaScreen(title: preparationTitle, subtitle: taskSubtitle, section: .speaking) {
            if let session = store.state.speaking.pendingRecording, model.phase != .requestingPermission {
                recoveryCard(session)
            }
            if context == nil {
                Picker("练习模式", selection: $draft.mode) {
                    ForEach(SpeakingMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(model.phase == .requestingPermission)
                .onChange(of: draft.mode) {
                    draft.preparation = nil
                    preparationInstant = nil
                    saveDraft()
                }
            }
            if kind == .part2 { preparationClock }
            if kind.isQuestionSet, let firstQuestion = cue.points.first {
                questionCard(firstQuestion, index: 0)
                Text("全组 \(cue.points.count) 问。一段录音内依次回答，最多 \(Int(kind.recordingLimit) / 60) 分钟。")
                    .font(.subheadline)
                    .foregroundStyle(MolaTheme.muted)
            } else if kind == .part2, entry == .test, draft.preparation == nil {
                MolaCard {
                    Label("开始准备后显示题卡", systemImage: "doc.text")
                        .font(.subheadline.weight(.semibold))
                    Text("你有一分钟读题和记关键词。")
                        .font(.subheadline)
                        .foregroundStyle(MolaTheme.muted)
                }
            } else {
                promptCard
                if kind == .part2, entry == .test {
                    TimelineView(.periodic(from: .now, by: 0.5)) { context in
                        notesCard.disabled(secondsRemaining(at: context.date) == 0)
                    }
                } else {
                    notesCard
                }
            }

            if entry != .test, recordingMode == .study, model.phase != .requestingPermission {
                SpeakingModelResponseCard(store: store, cue: cue, kind: kind, placement: .practice)
            }
            if let problem = draftProblem ?? model.errorMessage {
                Text(problem).font(.footnote).foregroundStyle(MolaTheme.error)
            }
            if model.permissionWasDenied {
                MolaSecondaryButton("打开系统设置", icon: "gear") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            } else {
                Label(model.hasPermission ? "麦克风已授权，录音保存在本机" : "开始回答时申请麦克风权限",
                      systemImage: model.hasPermission ? "lock" : "mic")
                    .font(.footnote)
                    .foregroundStyle(MolaTheme.muted)
            }
            if model.phase == .requestingPermission {
                ProgressView("正在等待麦克风权限")
            }
        }
        .safeAreaInset(edge: .bottom) {
            TimelineView(.periodic(from: .now, by: 0.5)) { context in
                let remaining = secondsRemaining(at: context.date)
                let timedIsReady = kind != .part2 || recordingMode == .study || remaining == 0
                MolaButton(kind == .short ? "开始短回答" : "开始录音回答", icon: "mic") {
                    guard saveDraft() else { return }
                    Task {
                        await model.start(cue: cue, mode: recordingMode, previousAttemptID: previousAttemptID, context: self.context)
                    }
                }
                .accessibilityIdentifier("speaking.startRecording")
                .disabled(!timedIsReady || store.state.speaking.pendingRecording != nil || model.phase == .requestingPermission)
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 20)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(MolaTheme.background)
        }
    }

    private var preparationClock: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let remaining = secondsRemaining(at: context.date) ?? 60
            MolaCard(tint: MolaTheme.lavender) {
                HStack {
                    Label("准备时间", systemImage: "timer")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 8)
                    Text(SpeakingUseCases.clockText(Double(remaining)))
                        .font(.title2.monospacedDigit().bold())
                        .accessibilityLabel("准备剩余 \(remaining) 秒")
                }
                ProgressView(value: Double(remaining), total: 60)
                    .tint(MolaTheme.link)
                    .accessibilityHidden(true)
                if draft.preparation != nil {
                    if remaining == 0 {
                        Text("准备时间到，可以开始回答。").font(.footnote).foregroundStyle(MolaTheme.muted)
                    }
                    if entry != .test {
                        Button("重新计时", action: beginPreparation)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(MolaTheme.link)
                            .frame(minHeight: 44)
                    }
                } else {
                    Button("开始 1 分钟准备", action: beginPreparation)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MolaTheme.link)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("speaking.startPreparation")
                }
            }
        }
    }

    var recordingPage: some View {
        MolaScreen(title: model.phase == .paused ? "录音已暂停" : "正在录音", subtitle: taskSubtitle, section: .speaking) {
            MolaCard(tint: MolaTheme.peach) {
                VStack(spacing: 12) {
                    Label(model.phase == .paused ? "暂停" : "正在录制", systemImage: model.phase == .paused ? "pause.circle" : "record.circle")
                        .font(.headline)
                        .foregroundStyle(MolaTheme.warning)
                    Text(SpeakingUseCases.clockText(model.elapsed))
                        .font(.system(.largeTitle, design: .rounded).monospacedDigit().bold())
                        .accessibilityLabel("已录 \(Int(model.elapsed)) 秒")
                    Text("最长 \(SpeakingUseCases.clockText(kind.recordingLimit))")
                        .font(.subheadline)
                        .foregroundStyle(MolaTheme.muted)
                    recordingMeter
                    if model.lowInputLevel {
                        Text("输入音量较低，可检查麦克风或靠近设备。")
                            .font(.footnote)
                            .foregroundStyle(MolaTheme.warning)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            if kind.isQuestionSet, cue.points.indices.contains(model.activeQuestionIndex) {
                questionCard(cue.points[model.activeQuestionIndex], index: model.activeQuestionIndex)
                if model.activeQuestionIndex + 1 < cue.points.count {
                    MolaSecondaryButton("回答完毕，下一问", icon: "arrow.right") { model.nextQuestion() }
                        .disabled(model.phase == .paused || model.elapsed - model.questionOffset < 1)
                        .accessibilityIdentifier("speaking.nextQuestion")
                }
            } else {
                promptCard
            }
            if !kind.isQuestionSet, !draft.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                MolaCard {
                    DisclosureGroup("你的关键词") {
                        Text(draft.notes).font(.subheadline)
                    }
                    .tint(MolaTheme.link)
                }
            }
            Label("结束后保存到本机。", systemImage: "lock")
                .font(.footnote)
                .foregroundStyle(MolaTheme.muted)
            if let error = model.errorMessage {
                Text(error).font(.footnote).foregroundStyle(MolaTheme.error)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 6) {
                if recordingMode.canPause {
                    MolaSecondaryButton(model.phase == .paused ? "继续录音" : "暂停", icon: model.phase == .paused ? "play" : "pause") {
                        model.togglePause()
                    }
                }
                MolaButton(entry == .test ? "结束并提交" : "结束并保存录音", icon: "stop.fill") {
                    if entry == .test, kind.isQuestionSet,
                       model.activeQuestionIndex + 1 < cue.points.count || model.elapsed - model.questionOffset < 1 {
                        confirmPartialSubmission = true
                    } else {
                        model.finish()
                    }
                }
                .accessibilityIdentifier("speaking.submitRecording")
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 20)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(MolaTheme.paper)
        }
    }

    private var promptCard: some View {
        MolaCard {
            Text(kind == .short ? "20–40 秒短回答" : "CUE CARD")
                .font(.caption.bold())
                .foregroundStyle(MolaTheme.muted)
            Text(cue.prompt)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            if kind == .part2 {
                Text("You should say:")
                    .font(.subheadline)
                    .foregroundStyle(MolaTheme.muted)
                    .padding(.top, 5)
                ForEach(cue.points, id: \.self) { point in
                    Text("•  \(point)").font(.subheadline)
                }
            }
        }
    }

    private var notesCard: some View {
        MolaCard {
            Text("留几个关键词").font(.headline)
            SpeakingTextEditor(text: $draft.notes, prompt: "写下想说的经历或例子", minimumHeight: 70)
                .accessibilityIdentifier("speaking.notes")
        }
    }

    private func questionCard(_ question: String, index: Int) -> some View {
        MolaCard {
            Text("第 \(index + 1) / \(cue.points.count) 问")
                .font(.caption.bold())
                .foregroundStyle(MolaTheme.muted)
            Text(question)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var recordingMeter: some View {
        HStack(spacing: 4) {
            ForEach(Array(model.samples.enumerated()), id: \.offset) { _, sample in
                Capsule()
                    .fill(MolaTheme.warning.opacity(0.75))
                    .frame(width: 4, height: max(4, 35 * sample))
            }
        }
        .frame(height: 38)
        .accessibilityHidden(true)
    }

    private func recoveryCard(_ session: SpeakingRecordingSession) -> some View {
        MolaCard(tint: MolaTheme.peach) {
            Label("待恢复的口语录音", systemImage: "waveform.badge.exclamationmark")
                .font(.headline)
                .foregroundStyle(MolaTheme.warning)
            Text("\(session.cue.title) · \(session.startedAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.subheadline)
            MolaButton("检查并恢复片段") { model.recover() }
            Button("丢弃片段", role: .destructive) { confirmDiscard = true }
                .frame(minHeight: 44)
        }
    }

    private func beginPreparation() {
        guard entry != .test || draft.preparation == nil else { return }
        let previousPreparation = draft.preparation
        let previousInstant = preparationInstant
        preparationInstant = ContinuousClock().now
        draft.preparation = SpeakingPreparation(startedAt: .now)
        if !saveDraft() {
            draft.preparation = previousPreparation
            preparationInstant = previousInstant
        }
    }

    private func secondsRemaining(at date: Date) -> Int? {
        if let instant = preparationInstant {
            let elapsed = instant.duration(to: ContinuousClock().now).components.seconds
            return max(0, Int(SpeakingPreparation.duration) - Int(elapsed))
        }
        return draft.preparation?.secondsRemaining(at: date)
    }

    private func completedSelectedTask(_ id: UUID?) -> Bool {
        guard let id else { return false }
        return store.state.speaking.attempts.contains { $0.id == id && $0.cue == cue && $0.context == context }
    }

    @discardableResult
    private func saveDraft() -> Bool {
        guard store.replacementCount == initialReplacementCount else { return false }
        if completedSelectedTask(model.completedAttemptID) { return true }
        let saved = store.state.speaking.draft(for: cue, context: context)
        guard draft.notes != saved.notes || draft.mode != saved.mode ||
              draft.preparation?.startedAt != saved.preparation?.startedAt else { return true }
        do {
            try SpeakingUseCases.saveDraft(draft, in: store, cue: cue, context: context)
            draftProblem = nil
            return true
        } catch {
            draftProblem = error.localizedDescription
            return false
        }
    }
}

struct SpeakingTextEditor: View {
    @Binding var text: String
    let prompt: String
    var minimumHeight: CGFloat = 96
    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(prompt)
                    .foregroundStyle(MolaTheme.muted)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 10)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            TextEditor(text: $text)
                .focused($focused)
                .scrollContentBackground(.hidden)
                .background(.clear)
                .padding(6)
                .frame(minHeight: minimumHeight)
                .foregroundStyle(MolaTheme.ink)
                .accessibilityLabel(prompt)
        }
        .font(.body)
        .background(MolaTheme.background, in: RoundedRectangle(cornerRadius: 11))
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                if focused {
                    Spacer()
                    Button("收起键盘") { focused = false }
                }
            }
        }
    }
}
