import SwiftUI

struct ShortSpeakingHome: View {
    let store: StudyStore
    @State private var selectedCue: SpeakingCue?

    var body: some View {
        MolaListScreen(title: "短口语", section: .speaking) {
            if let unfinished = unfinishedCue {
                Section("录音草稿") {
                    Button { selectedCue = unfinished } label: {
                        MolaRow(unfinished.title, icon: "play")
                    }
                    .accessibilityIdentifier("shortSpeaking.resume")
                }
            }
            Section {
                ForEach(SpeakingCatalog.shortTasks) { task in
                    Button {
                        selectedCue = task.cue
                    } label: {
                        MolaRow(task.cue.title, subtitle: task.cue.prompt, icon: "mic",
                                detail: isUnfinished(task) ? "有草稿" : "约 \(task.estimatedMinutes) 分钟")
                    }
                    .accessibilityIdentifier("shortSpeaking.task.\(task.id)")
                }
            } header: {
                Text("练习话题")
            } footer: {
                Text("用 20–40 秒回答一个小问题")
            }
            if let recent = store.state.speaking.attempts.last(where: { $0.entry == .learning }) {
                Section("最近录音") {
                    NavigationLink {
                        SpeakingResponseView(store: store, attemptID: recent.id)
                    } label: {
                        MolaRow(recent.cue.title,
                                subtitle: "\(recent.entry.title) · \(recent.summaryLabel) · \(recent.date.formatted(date: .abbreviated, time: .shortened))",
                                icon: "waveform", detail: SpeakingUseCases.clockText(recent.duration), showsChevron: false)
                    }
                }
            }
        }
        .navigationDestination(item: $selectedCue) { cue in
            SpeakingHome(store: store, cue: cue, context: shortContext) {
                selectedCue = nil
            }
        }
    }

    private let shortContext = SpeakingTaskContext(kind: .short, entry: .learning)

    private var unfinishedCue: SpeakingCue? {
        if let pending = store.state.speaking.pendingRecording, pending.context == shortContext {
            return pending.cue
        }
        return SpeakingCatalog.shortTasks.first(where: isUnfinished)?.cue
    }

    private func isUnfinished(_ task: SpeakingTask) -> Bool {
        store.state.speaking.hasUnfinishedAnswer(for: task.cue, context: shortContext)
    }
}

struct SpeakingTestsHome: View {
    let store: StudyStore

    @State private var part: SpeakingTaskKind
    @State private var difficulty: SpeakingDifficulty?
    @State private var questionCount: Int?
    @State private var minutes: Int?
    @State private var completed: Bool?
    @State private var showsFilters = false
    @State private var query = ""
    @State private var editingSearch = false
    @Environment(\.dynamicTypeSize) private var typeSize

    init(store: StudyStore) {
        self.store = store
        _part = State(initialValue: SpeakingCatalog.unfinishedTest(in: store.state.speaking)?.context.kind ?? .part2)
    }

    var body: some View {
        let matches = tasks
        MolaSubjectDirectory(title: "口语", section: .speaking, cover: "SpeakingCover", editingSearch: editingSearch) {
            Section {
                MolaDirectorySearchBar(prompt: "搜索题目", identifier: "speakingTests.search",
                                       text: $query, editing: $editingSearch) {
                    Group {
                        if typeSize >= .xxLarge {
                            MolaCompactPicker("口语 Part", value: part.title, selection: $part) { partOptions }
                        } else {
                            Picker("口语 Part", selection: $part) { partOptions }.pickerStyle(.segmented)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .accessibilityIdentifier("speakingTests.parts")
                    MolaDirectoryFilterButton(active: filterCount, iconOnly: true) { showsFilters = true }
                        .accessibilityIdentifier("speakingTests.filters")
                }
            }
            if !editingSearch, query.isEmpty, let continuation = sourceTasks.first(where: unfinished) {
                Section("未交试卷") {
                    NavigationLink {
                        SpeakingHome(store: store, cue: continuation.cue,
                                     context: SpeakingTaskContext(kind: continuation.kind, entry: .test))
                    } label: {
                        MolaRow("打开草稿", subtitle: continuation.cue.title, icon: "play.circle", showsChevron: false)
                    }
                }
            }
            Section {
                if matches.isEmpty {
                    Text("没有符合条件的题目").font(.headline)
                    if !query.isEmpty {
                        Button("清空搜索") { query = "" }
                    } else {
                        Button("清除筛选", action: resetFilters)
                    }
                }
                ForEach(matches) { task in
                    NavigationLink {
                        SpeakingTaskDetail(store: store, task: task)
                    } label: {
                        MolaRow(task.cue.title,
                                subtitle: "\(task.difficulty.rawValue) · \(task.questionCount) 题 · 约 \(task.estimatedMinutes) 分钟",
                                icon: task.kind.isQuestionSet ? "text.bubble" : "doc.text",
                                detail: finished(task) ? "已提交" : nil, showsChevron: false)
                    }
                    .accessibilityIdentifier("speakingTests.task.\(task.id)")
                }
            }
            let legacyCue = store.state.speaking.pendingRecording.flatMap { $0.context == nil ? $0.cue : nil }
            if !editingSearch, query.isEmpty, legacyCue != nil || store.state.speaking.draft.isUnfinished {
                Section("已有练习") {
                    NavigationLink {
                        SpeakingHome(store: store, cue: legacyCue ?? .learningASkill)
                    } label: {
                        MolaRow("打开口语草稿", subtitle: (legacyCue ?? .learningASkill).title,
                                icon: "clock.arrow.circlepath", showsChevron: false)
                    }
                }
            }
        }
        .onChange(of: part) { resetFilters() }
        .onDisappear { MolaDirectorySearchField.finishEditing($editingSearch) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if editingSearch {
                    Button("完成") { MolaDirectorySearchField.finishEditing($editingSearch) }
                        .accessibilityIdentifier("speakingTests.finishSearch")
                } else {
                    NavigationLink {
                        ShortSpeakingHome(store: store)
                    } label: { Text("短口语") }
                    .accessibilityHint(store.state.speaking.hasUnfinishedShortTask ? "打开口语草稿" : "选话题录音")
                    .accessibilityIdentifier("speaking.shortPractice")
                }
            }
        }
        .sheet(isPresented: $showsFilters) {
            MolaDirectoryFilterSheet(title: "口语筛选", resultTitle: "查看题目", section: .speaking,
                                     active: filterCount > 0, clear: resetFilters) { filters }
        }
    }

    @ViewBuilder private var partOptions: some View {
        Text("Part 1").tag(SpeakingTaskKind.part1)
        Text("Part 2").tag(SpeakingTaskKind.part2)
        Text("Part 3").tag(SpeakingTaskKind.part3)
    }

    private var filterCount: Int {
        [difficulty != nil, questionCount != nil, minutes != nil, completed != nil].filter { $0 }.count
    }

    @ViewBuilder private var filters: some View {
        MolaSelectionRow("难度", value: difficulty?.rawValue ?? "全部难度", selection: $difficulty) {
            Text("全部难度").tag(nil as SpeakingDifficulty?)
            ForEach(SpeakingDifficulty.allCases) { value in Text(value.rawValue).tag(Optional(value)) }
        }
        MolaSelectionRow("题量", value: questionCount.map { "\($0) 题" } ?? "全部题量", selection: $questionCount) {
            Text("全部题量").tag(nil as Int?)
            let counts = Set(sourceTasks.map(\.questionCount)).sorted()
            ForEach(counts, id: \.self) { count in Text("\(count) 题").tag(Optional(count)) }
        }
        MolaSelectionRow("预计用时", value: minutes.map { "约 \($0) 分钟" } ?? "全部用时", selection: $minutes) {
            Text("全部用时").tag(nil as Int?)
            let times = Set(sourceTasks.map(\.estimatedMinutes)).sorted()
            ForEach(times, id: \.self) { time in Text("约 \(time) 分钟").tag(Optional(time)) }
        }
        let completion = completed.map { $0 ? "有已提交测试" : "未提交正式测试" } ?? "全部状态"
        MolaSelectionRow("完成状态", value: completion, selection: $completed) {
            Text("全部状态").tag(nil as Bool?)
            Text("有已提交测试").tag(Optional(true))
            Text("未提交正式测试").tag(Optional(false))
        }
    }

    private var sourceTasks: [SpeakingTask] {
        switch part {
        case .part1: SpeakingCatalog.part1Tasks
        case .part3: SpeakingCatalog.part3Tasks
        default: SpeakingCatalog.part2Tasks
        }
    }

    private var tasks: [SpeakingTask] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return sourceTasks.filter { task in
            (difficulty == nil || difficulty == task.difficulty) &&
            (questionCount == nil || questionCount == task.questionCount) &&
            (minutes == nil || minutes == task.estimatedMinutes) &&
            (completed == nil || completed == finished(task))
            && (term.isEmpty || task.cue.title.localizedStandardContains(term) || task.cue.prompt.localizedStandardContains(term)
                || task.cue.points.contains { $0.localizedStandardContains(term) })
        }
    }

    private func resetFilters() {
        difficulty = nil
        questionCount = nil
        minutes = nil
        completed = nil
    }

    private func unfinished(_ task: SpeakingTask) -> Bool {
        store.state.speaking.hasUnfinishedAnswer(for: task.cue, context: SpeakingTaskContext(kind: task.kind, entry: .test))
    }

    private func finished(_ task: SpeakingTask) -> Bool {
        store.state.speaking.attempts.contains {
            $0.cue.id == task.cue.id && $0.cue.version == task.cue.version && $0.isCompletedTest
        }
    }
}

struct SpeakingTaskDetail: View {
    let store: StudyStore
    let task: SpeakingTask

    var body: some View {
        MolaScreen(title: task.cue.title, subtitle: "口语测试 · \(task.kind.title)", section: .speaking) {
            MolaCard(tint: MolaTheme.pale) {
                Text("作答规则").font(.headline)
                Text("\(task.questionCount) 题 · 约 \(task.estimatedMinutes) 分钟 · \(task.difficulty.rawValue)")
                    .font(.subheadline.weight(.semibold))
                Text(task.kind.isQuestionSet
                    ? "一段录音内依次回答各问，平均每问约 \(Int(task.recordingLimit) / max(1, task.questionCount)) 秒。本组最多录音 \(Int(task.recordingLimit) / 60) 分钟。"
                    : "阅读题卡后准备 1 分钟，再录音回答，最长 2 分钟。")
                    .font(.body)
                Label("录音期间连续计时。中断时保留已录片段。", systemImage: "timer")
                    .font(.footnote)
                    .foregroundStyle(MolaTheme.muted)
                if store.state.speaking.hasSeen(task.cue) {
                    Label("已接触过这道题", systemImage: "clock")
                        .font(.footnote)
                        .foregroundStyle(MolaTheme.muted)
                }
            }
            MolaCard {
                Text("提交后").font(.headline)
                Text(task.kind == .part3 ? "回听原录音，检查观点、解释、例子与不同角度，按题自评。" : "回听原录音，按题自评。启用个人 AI 后可提交回答文本获取建议。")
                    .font(.subheadline)
                    .foregroundStyle(MolaTheme.muted)
            }
            NavigationLink {
                SpeakingHome(store: store, cue: task.cue, context: SpeakingTaskContext(kind: task.kind, entry: .test))
            } label: {
                MolaActionLabel(hasDraft ? "打开本次测试" : "开始测试", icon: "mic")
            }
            .buttonStyle(MolaActionStyle())
            .accessibilityIdentifier("speakingTests.start")
            NavigationLink {
                SpeakingHome(store: store, cue: task.cue, context: SpeakingTaskContext(kind: task.kind, entry: .practice))
            } label: {
                MolaActionLabel("先做辅助练习", icon: "arrow.clockwise")
            }
            .buttonStyle(MolaActionStyle(prominent: false))
            .accessibilityIdentifier("speakingTests.practice")
            SpeakingModelResponseCard(store: store, cue: task.cue, kind: task.kind, placement: .task)
            if !attempts.isEmpty {
                MolaCard {
                    Text("历次回答").font(.headline).accessibilityAddTraits(.isHeader)
                    ForEach(attempts) { attempt in
                        NavigationLink {
                            SpeakingResponseView(store: store, attemptID: attempt.id)
                        } label: {
                            SpeakingResultRow(attempt: attempt)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var hasDraft: Bool {
        let context = SpeakingTaskContext(kind: task.kind, entry: .test)
        return store.state.speaking.hasUnfinishedAnswer(for: task.cue, context: context)
    }

    private var attempts: [SpeakingAttempt] {
        store.state.speaking.attempts.reversed().filter { $0.cue.id == task.id && $0.cue.version == task.cue.version }
    }
}

private struct SpeakingResultRow: View {
    let attempt: SpeakingAttempt

    var body: some View {
        MolaRow(attempt.cue.title,
                subtitle: "\(attempt.entry.title) · \(attempt.summaryLabel) · \(attempt.date.formatted(date: .abbreviated, time: .shortened))",
                icon: "waveform", detail: SpeakingUseCases.clockText(attempt.duration))
    }
}
