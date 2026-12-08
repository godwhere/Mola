import SwiftUI

struct ListeningTestsHome: View {
    let store: StudyStore

    @State private var questionType = ChoiceFilter.all
    @State private var difficulty: ListeningDifficulty?
    @State private var length = LengthFilter.all
    @State private var timeLimit: Int?
    @State private var completion = CompletionFilter.all
    @State private var showsFilters = false
    @State private var query = ""
    @State private var editingSearch = false

    private enum ChoiceFilter: String, CaseIterable {
        case all = "全部题型", choice = "单选", fill = "填空", multiple = "多选"
    }

    private enum LengthFilter: String, CaseIterable {
        case all = "全部", short = "3 题以内", group = "4 题以上"
    }

    private enum CompletionFilter: String, CaseIterable {
        case all = "全部", open = "未提交", done = "已提交"
    }

    var body: some View {
        let matches = tests
        MolaSubjectDirectory(title: "听力", section: .listening, cover: "ListeningCover", editingSearch: editingSearch) {
            if !editingSearch, let run = store.state.learning.activeListeningTest {
                Section("未交试卷") {
                    NavigationLink {
                        ListeningPractice(store: store, runID: run.id)
                    } label: {
                        MolaRow("打开听力试卷", subtitle: run.material.title, icon: "timer",
                                detail: run.remaining(at: .now) == 0 ? "待查看" : "进行中", showsChevron: false)
                    }
                }
            }

            if !editingSearch, let legacy = store.state.learning.listeningRuns.last(where: { !$0.isTest && $0.submittedAt == nil }) {
                Section("已有练习") {
                    NavigationLink {
                        ListeningPractice(store: store, runID: legacy.id)
                    } label: {
                        MolaRow("打开听力草稿", subtitle: legacy.material.title, icon: "clock.arrow.circlepath", showsChevron: false)
                    }
                }
            }

            Section {
                MolaDirectorySearchBar(prompt: "搜索题组标题", identifier: "listening.search",
                                       text: $query, editing: $editingSearch) {
                    MolaCompactPicker("题型", value: questionType.rawValue, selection: $questionType) {
                        let types = availableTypes
                        ForEach(ChoiceFilter.allCases.filter { $0 == .all || types.contains($0) }, id: \.self) {
                            Text($0.rawValue).tag($0)
                        }
                    }
                    .accessibilityIdentifier("listening.kind")
                    MolaDirectoryFilterButton(active: filterCount) { showsFilters = true }
                        .accessibilityIdentifier("listening.filters")
                }
            }
            Section {
                if matches.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("没有匹配的题组").font(.headline)
                        if !query.isEmpty {
                            Button("清空搜索") { query = "" }.buttonStyle(.borderless)
                        } else {
                            Button("清除筛选") {
                                questionType = .all
                                clearFilters()
                            }
                            .buttonStyle(.borderless)
                        }
                    }.padding(.vertical, 4)
                }
                ForEach(matches) { test in
                    NavigationLink {
                        ListeningMaterialDetail(store: store, test: test)
                    } label: {
                        testRow(test)
                    }
                    .accessibilityIdentifier("listening.test.\(test.id)")
                }
            }
        }
        .onDisappear { MolaDirectorySearchField.finishEditing($editingSearch) }
        .modifier(MolaDirectorySearchNavigation(editing: editingSearch, title: "\(matches.count) 个题组",
                                                identifier: "listening.finishSearch") {
            MolaDirectorySearchField.finishEditing($editingSearch)
        })
        .toolbar {
            if !editingSearch {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        ShortListeningHome(store: store)
                    } label: { Text("短听力") }
                    .accessibilityHint(store.state.learning.latestUnfinishedLesson == nil ? "按主题练听辨" : "打开听辨练习")
                    .accessibilityIdentifier("listening.shortPractice")
                }
            }
        }
        .sheet(isPresented: $showsFilters) {
            MolaDirectoryFilterSheet(title: "听力筛选", resultTitle: "查看题组", section: .listening,
                                     active: filterCount > 0, clear: clearFilters) { fields }
        }
    }

    private var filterCount: Int {
        [difficulty != nil, length != .all, timeLimit != nil, completion != .all].filter { $0 }.count
    }

    private var availableTypes: Set<ChoiceFilter> {
        Set(LearningCatalog.listeningTests.flatMap { types($0.material) })
    }

    private func clearFilters() {
        difficulty = nil
        length = .all
        timeLimit = nil
        completion = .all
    }

    @ViewBuilder private var fields: some View {
        MolaSelectionRow("难度", value: difficulty?.label ?? "全部", selection: $difficulty) {
            Text("全部").tag(ListeningDifficulty?.none)
            ForEach(ListeningDifficulty.allCases) { Text($0.label).tag(Optional($0)) }
        }
        MolaSelectionRow("题量", value: length.rawValue, selection: $length) {
            ForEach(LengthFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        MolaSelectionRow("时长", value: timeLimit.map(listeningDuration) ?? "全部", selection: $timeLimit) {
            Text("全部").tag(Int?.none)
            ForEach(Array(Set(LearningCatalog.listeningTests.map(\.rules.durationSeconds))).sorted(), id: \.self) { seconds in
                Text(listeningDuration(seconds)).tag(Optional(seconds))
            }
        }
        MolaSelectionRow("状态", value: completion.rawValue, selection: $completion) {
            ForEach(CompletionFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
    }

    private var tests: [ListeningTest] {
        let title = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return LearningCatalog.listeningTests.filter { test in
            guard title.isEmpty || test.material.title.localizedStandardContains(title) else { return false }
            let done = latestRun(test)?.submittedAt != nil
            let count = test.material.questions.count
            return (difficulty == nil || difficulty == test.rules.difficulty) &&
                (timeLimit == nil || timeLimit == test.rules.durationSeconds) &&
                (length == .all || (length == .short ? count <= 3 : count >= 4)) &&
                (completion == .all || (completion == .done ? done : !done)) &&
                (questionType == .all || types(test.material).contains(questionType))
        }
    }

    private func latestRun(_ test: ListeningTest) -> ListeningRun? {
        store.state.learning.listeningRuns.last { $0.isTest && $0.material.id == test.id }
    }

    private func types(_ material: ListeningMaterial) -> Set<ChoiceFilter> {
        Set(material.questions.map { question in
            switch question.rule {
            case .choice: .choice
            case .text: .fill
            case .multiple: .multiple
            }
        })
    }

    private func testRow(_ test: ListeningTest) -> some View {
        let details = [
            test.material.listeningFocus,
            "\(test.rules.difficulty.label) · \(test.material.questions.count) 题 · \(listeningDuration(test.rules.durationSeconds))",
            listeningQuestionTypes(test.material)
        ].compactMap { $0 }.joined(separator: "\n")
        return MolaRow(test.material.title, subtitle: details, icon: "headphones", detail: status(test), showsChevron: false)
    }

    private func status(_ test: ListeningTest) -> String {
        guard ListeningAudio.sourceURL(test.material) != nil else { return "缺少音轨" }
        if let run = latestRun(test) {
            if run.submittedAt == nil { return "进行中" }
            if run.interruption != nil { return "已中断" }
            return "已提交"
        }
        return "离线可测"
    }
}

private extension ListeningMaterial {
    // Imported subtitles repeat the source and question count. Local subtitles describe the listening task.
    var listeningFocus: String? { subtitle.hasPrefix(sourceName) ? nil : subtitle }
}

struct ListeningMaterialDetail: View {
    let store: StudyStore
    let material: ListeningMaterial
    let test: ListeningTest?

    @State private var runID: UUID?
    @State private var error: String?

    init(store: StudyStore, test: ListeningTest) {
        self.store = store
        self.material = test.material
        self.test = test
    }

    init(store: StudyStore, material: ListeningMaterial) {
        self.store = store
        self.material = material
        self.test = LearningCatalog.listeningTests.first { $0.id == material.id && $0.material.version == material.version }
    }

    var body: some View {
        MolaScreen(title: material.title, subtitle: "Academic 听力测试", section: .listening) {
            if let test {
                detail(test)
            } else {
                LearningEmptyCard(title: "这是此前的练习材料", message: "历史作答和逐题回放可从学习记录打开。", icon: "headphones")
            }
        }
        .navigationDestination(item: $runID) { id in ListeningPractice(store: store, runID: id) }

    }

    @ViewBuilder
    private func detail(_ test: ListeningTest) -> some View {
        MolaCard(tint: MolaTheme.pale) {
            VStack(alignment: .leading, spacing: 9) {
                if let focus = material.listeningFocus {
                    Text(focus).font(.title2.bold()).foregroundStyle(MolaTheme.primaryText)
                }
                Text("\(test.rules.difficulty.label) · \(listeningQuestionTypes(material))")
                    .font(.subheadline).foregroundStyle(MolaTheme.muted)
                HStack(spacing: 8) {
                    LearningMetric(value: "\(material.questions.count) 题", title: "题量", tint: MolaTheme.surface)
                    LearningMetric(value: listeningDuration(test.rules.durationSeconds), title: "时间限制", tint: MolaTheme.surface)
                    LearningMetric(value: "1 次", title: "可播放", tint: MolaTheme.surface)
                }
            }
        }
        MolaCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("开始前").font(.headline)
                rule("预计 \(listeningDuration(test.rules.durationSeconds))。切换到后台时计时继续。", icon: "timer")
                rule("开始后点播放听完整段，按题面的格式选择或填空。", icon: "headphones")
                rule("交卷后查看正确率、错题原因、原文和定位音频。", icon: "doc.text.magnifyingglass")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        if store.state.learning.hasSeen(material), active == nil {
            Label("你已接触过这条材料，本次会记为复测。", systemImage: "arrow.clockwise")
                .font(.footnote).foregroundStyle(MolaTheme.muted)
        }
        if let previous = store.state.learning.listeningRuns.last(where: {
            $0.isTest && $0.material.id == test.id && $0.submittedAt != nil
        }) {
            NavigationLink {
                ListeningResults(store: store, runID: previous.id)
            } label: {
                MolaRow("查看上次结果", icon: "chart.bar")
            }
            .buttonStyle(.plain)
        }
        MolaButton(active == nil ? "确认开始测试" : "打开试卷") {
            if let active { runID = active.id } else { start(test) }
        }
        .disabled(active == nil && !playable)
        .accessibilityIdentifier("listening.start")
        LearningInlineIssue(error: playable ? error : "本机缺少可播放的音轨。")
    }

    private var playable: Bool { ListeningAudio.sourceURL(material) != nil }

    private var active: ListeningRun? {
        guard let test else { return nil }
        return store.state.learning.listeningRuns.last {
            $0.isTest && $0.material.id == test.id && $0.testRules == test.rules && $0.submittedAt == nil
        }
    }

    private func rule(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.subheadline).foregroundStyle(MolaTheme.primaryText)
    }

    private func start(_ test: ListeningTest) {
        do {
            try ListeningAudio.validatePlayable(material)
            var id: UUID?
            try store.update { state in id = state.learning.startListeningTest(test, at: .now) }
            runID = id
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private func listeningDuration(_ seconds: Int) -> String {
    let minutes = seconds / 60
    let remainder = seconds % 60
    return remainder == 0 ? "\(minutes) 分钟" : "\(minutes) 分 \(remainder) 秒"
}

private func listeningQuestionTypes(_ material: ListeningMaterial) -> String {
    if material.questions.allSatisfy({ if case .choice = $0.rule { return true }; return false }) {
        return "单选"
    }
    if material.questions.allSatisfy({ if case .text = $0.rule { return true }; return false }) {
        return "填空"
    }
    return "单选与填空"
}
