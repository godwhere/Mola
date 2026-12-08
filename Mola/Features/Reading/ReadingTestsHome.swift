import SwiftUI

struct ReadingTestsHome: View {
    let store: StudyStore

    @State private var filters = ReadingTestFilters()
    @State private var showsFilters = false
    @State private var query = ""
    @State private var editingSearch = false
    @State private var error: String?
    @Environment(\.scenePhase) private var scene

    var body: some View {
        let matches = filtered
        MolaSubjectDirectory(title: "阅读", section: .reading, cover: "FoundationArticleCover", editingSearch: editingSearch) {
            if !editingSearch, let active = store.state.reading.activeRun {
                Section("未交试卷") {
                    NavigationLink {
                        ReadingTestView(store: store, runID: active.id)
                    } label: {
                        MolaRow("打开阅读试卷", subtitle: active.set.title, icon: "clock.arrow.circlepath", showsChevron: false)
                    }
                    .accessibilityIdentifier("reading.resume")
                }
            }

            Section {
                MolaDirectorySearchBar(prompt: "搜索题组标题", identifier: "reading.search",
                                       text: $query, editing: $editingSearch) {
                    MolaCompactPicker("题型", value: filters.kind?.title ?? "全部题型", selection: $filters.kind) {
                        Text("全部题型").tag(ReadingQuestionKind?.none)
                        ForEach(ReadingQuestionKind.allCases) { Text($0.title).tag(Optional($0)) }
                    }
                    .accessibilityIdentifier("reading.kind")
                    MolaDirectoryFilterButton(active: filters.additionalCount) { showsFilters = true }
                        .accessibilityIdentifier("reading.filters")
                }
            }
            Section {
                if matches.isEmpty {
                    Text("没有符合条件的题组").font(.headline)
                    if !query.isEmpty {
                        Button("清空搜索") { query = "" }
                    } else {
                        Button("清除筛选") { filters = ReadingTestFilters() }
                    }
                }
                ForEach(matches) { set in
                    NavigationLink {
                        ReadingTestDetail(store: store, set: set)
                    } label: {
                        MolaRow(set.title,
                                subtitle: "\(set.difficulty.title) · \(set.questions.count) 题 · \(set.limitLabel) · \(availability(for: set))\n\(set.questionKinds.map(\.title).joined(separator: " · "))",
                                icon: "text.alignleft", showsChevron: false)
                    }
                    .accessibilityIdentifier("reading.set.\(set.id)")
                }
            }
            if let error { Section { ResourceNotice(text: error, isError: true) } }
        }
        .onDisappear { MolaDirectorySearchField.finishEditing($editingSearch) }
        .modifier(MolaDirectorySearchNavigation(editing: editingSearch, title: "\(matches.count) 个题组",
                                                identifier: "reading.finishSearch") {
            MolaDirectorySearchField.finishEditing($editingSearch)
        })
        .sheet(isPresented: $showsFilters) {
            ReadingFiltersView(filters: $filters)
        }
        .task { settleTest() }
        .onChange(of: scene) { _, phase in if phase == .active { settleTest() } }
    }

    private var filtered: [ReadingTestSet] {
        let title = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return ReadingCatalog.tests.filter { set in
            guard title.isEmpty || set.title.localizedStandardContains(title) else { return false }
            let status: ReadingTestFilters.Status
            if store.state.reading.activeRun?.set.id == set.id {
                status = .inProgress
            } else {
                status = store.state.reading.attempts.contains { $0.run.set.id == set.id } ? .recorded : .new
            }
            return filters.matches(set, status: status)
        }
    }

    private func availability(for set: ReadingTestSet) -> String {
        if store.state.reading.activeRun?.set.id == set.id { return "进行中" }
        if let latest = store.state.reading.attempts.last(where: { $0.run.set.id == set.id }) {
            return latest.completion == .interrupted ? "中断记录已保存" : "已作答"
        }
        return (try? set.validateForRestore()) == nil ? "资料不可用" : "离线可用"
    }

    private func settleTest() {
        do { try ReadingUseCases.submitIfDue(in: store); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

struct ReadingTestDetail: View {
    let store: StudyStore
    let set: ReadingTestSet

    @State private var runID: UUID?
    @State private var error: String?

    var body: some View {
        let subtitle = set.summary.hasPrefix(set.sourceName) ? "Academic 阅读" : "Academic 阅读 · \(set.summary)"
        MolaScreen(title: set.title, subtitle: subtitle, section: .reading) {
            HStack(spacing: 8) {
                MolaMetric(value: set.difficulty.title, title: "难度")
                MolaMetric(value: "\(set.questions.count) 题", title: "题量")
                MolaMetric(value: set.limitLabel, title: "限时")
            }
            MolaCard(tint: MolaTheme.pale) {
                Text("作答规则").font(.headline).accessibilityAddTraits(.isHeader)
                Label(set.questionKinds.map(\.title).joined(separator: "、"), systemImage: "list.bullet.rectangle")
                Label("预计约 \(set.limitLabel)，确认开始后倒计时。", systemImage: "timer")
                Label("在原文与题目之间切换，可标记原文词句。", systemImage: "doc.text")
                Label("退到后台继续计时，到时提交已保存答案。", systemImage: "hourglass")
            }
            .font(.subheadline)
            MolaCard {
                Text("提交后").font(.headline)
                Text("查看得分、逐题答案、原文证据、同义改写和常见错因。逐题解析支持收藏。")
                    .font(.subheadline).foregroundStyle(MolaTheme.muted)
            }

            if let active = store.state.reading.activeRun {
                if active.set.id == set.id {
                    MolaButton("打开本场试卷", icon: "arrow.right") { runID = active.id }
                        .accessibilityIdentifier("reading.begin")
                } else {
                    ResourceNotice(text: "还有一场阅读测试进行中。")
                    MolaButton("打开「\(active.set.title)」", icon: "clock.arrow.circlepath") { runID = active.id }
                }
            } else if (try? set.validateForRestore()) != nil {
                MolaButton(latest != nil ? "确认再次开始" : "确认开始阅读测试", icon: "arrow.right", action: start)
                    .accessibilityIdentifier("reading.begin")
            } else {
                ResourceNotice(text: ReadingTestError.invalidTestSet.localizedDescription, isError: true)
            }

            if let latest {
                NavigationLink {
                    ReadingResultsView(store: store, attempt: latest)
                } label: {
                    MolaActionLabel("上次结果", icon: "clock")
                }
                .buttonStyle(MolaActionStyle(prominent: false))
            }
            if let error { ResourceNotice(text: error, isError: true) }
        }
        .navigationDestination(item: $runID) { ReadingTestView(store: store, runID: $0) }
        .task {
            do { try ReadingUseCases.submitIfDue(in: store) }
            catch { self.error = error.localizedDescription }
        }
    }

    private var latest: ReadingAttempt? {
        store.state.reading.attempts.last { $0.run.set.id == set.id }
    }

    private func start() {
        do {
            runID = try ReadingUseCases.beginTest(set, in: store)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct ReadingTestFilters {
    enum Status: String, CaseIterable, Identifiable {
        case new, inProgress, recorded

        var id: Self { self }
        var title: String {
            switch self {
            case .new: "未开始"
            case .inProgress: "进行中"
            case .recorded: "有作答记录"
            }
        }
    }

    var kind: ReadingQuestionKind?
    var difficulty: ReadingDifficulty?
    var atMostFourQuestions: Bool?
    var atMostSixMinutes: Bool?
    var status: Status?

    var additionalCount: Int {
        [difficulty != nil, atMostFourQuestions != nil, atMostSixMinutes != nil, status != nil].filter { $0 }.count
    }

    func matches(_ set: ReadingTestSet, status currentStatus: Status) -> Bool {
        (kind.map(set.questionKinds.contains) ?? true) &&
            (difficulty == nil || difficulty == set.difficulty) &&
            (atMostFourQuestions == nil || atMostFourQuestions == (set.questions.count <= 4)) &&
            (atMostSixMinutes == nil || atMostSixMinutes == (set.limitSeconds <= 360)) &&
            (status == nil || status == currentStatus)
    }
}

struct ReadingFiltersView: View {
    @Binding var filters: ReadingTestFilters

    var body: some View {
        MolaDirectoryFilterSheet(title: "阅读筛选", resultTitle: "查看题组", section: .reading,
                                 active: filters.additionalCount > 0, clear: { filters = ReadingTestFilters(kind: filters.kind) }) {
            MolaSelectionRow("难度", value: filters.difficulty?.title ?? "全部", selection: $filters.difficulty) {
                Text("全部").tag(ReadingDifficulty?.none)
                ForEach(ReadingDifficulty.allCases) { Text($0.title).tag(Optional($0)) }
            }
            let count = filters.atMostFourQuestions.map { $0 ? "4 题及以内" : "5 题及以上" } ?? "全部"
            MolaSelectionRow("题量", value: count, selection: $filters.atMostFourQuestions) {
                Text("全部").tag(Bool?.none)
                Text("4 题及以内").tag(Optional(true))
                Text("5 题及以上").tag(Optional(false))
            }
            let time = filters.atMostSixMinutes.map { $0 ? "6 分钟及以内" : "超过 6 分钟" } ?? "全部"
            MolaSelectionRow("预计用时", value: time, selection: $filters.atMostSixMinutes) {
                Text("全部").tag(Bool?.none)
                Text("6 分钟及以内").tag(Optional(true))
                Text("超过 6 分钟").tag(Optional(false))
            }
            MolaSelectionRow("完成状态", value: filters.status?.title ?? "全部", selection: $filters.status) {
                Text("全部").tag(ReadingTestFilters.Status?.none)
                ForEach(ReadingTestFilters.Status.allCases) { Text($0.title).tag(Optional($0)) }
            }
        }
    }
}
