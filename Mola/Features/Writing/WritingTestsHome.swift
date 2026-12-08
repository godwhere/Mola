import SwiftUI

struct WritingTestsHome: View {
    let store: StudyStore

    @State private var type: WritingQuestionType?
    @State private var taskNumber: Int?
    @State private var status = TestListFilter.all
    @State private var issue: String?
    @State private var showsFilters = false
    @State private var query = ""
    @State private var editingSearch = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let matches = tasks
        MolaSubjectDirectory(title: "写作", section: .writing, cover: "WritingCover", editingSearch: editingSearch) {
            Section {
                MolaDirectorySearchBar(prompt: "搜索题目", identifier: "writing.search",
                                       text: $query, editing: $editingSearch) {
                    Group {
                        if typeSize >= .xxLarge {
                            MolaCompactPicker("写作任务", value: taskNumber.map { "Task \($0)" } ?? "全部任务",
                                              selection: $taskNumber) { taskOptions }
                        } else {
                            Picker("写作任务", selection: $taskNumber) { taskOptions }.pickerStyle(.segmented)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .accessibilityIdentifier("writing.taskNumber")
                    MolaDirectoryFilterButton(active: filterCount, iconOnly: true) { showsFilters = true }
                        .accessibilityIdentifier("writing.filters")
                }
            }
            Section {
                if matches.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("没有匹配的任务").font(.headline)
                        if !query.isEmpty {
                            Button("清空搜索") { query = "" }.buttonStyle(.borderless)
                        } else {
                            Button("清除筛选") {
                                type = nil
                                status = .all
                            }
                            .buttonStyle(.borderless)
                        }
                    }.padding(.vertical, 4)
                }
                ForEach(matches) { task in
                    NavigationLink {
                        WritingTaskDetail(store: store, task: task)
                    } label: {
                        MolaRow(task.title,
                                subtitle: "\(task.taskLabel) · \(task.type.title) · \(task.timeLimit / 60) 分钟",
                                icon: "pencil.line", detail: statusText(task), showsChevron: false)
                    }
                    .accessibilityIdentifier("writing.task.\(task.id)")
                }
            }
            if let issue { Section { LearningInlineIssue(error: issue) } }
        }
        .onAppear {
            do { try WritingUseCases.submitExpired(in: store) }
            catch { issue = error.localizedDescription }
        }
        .onChange(of: taskNumber) { type = nil }
        .onDisappear { MolaDirectorySearchField.finishEditing($editingSearch) }
        .toolbar {
            if editingSearch {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { MolaDirectorySearchField.finishEditing($editingSearch) }
                        .accessibilityIdentifier("writing.finishSearch")
                }
            }
        }
        .sheet(isPresented: $showsFilters) {
            MolaDirectoryFilterSheet(title: "写作筛选", resultTitle: "查看任务", section: .writing,
                                     active: filterCount > 0, clear: { type = nil; status = .all }) {
                MolaSelectionRow("题型", value: type?.title ?? "全部题型", selection: $type) {
                    Text("全部题型").tag(Optional<WritingQuestionType>.none)
                    ForEach(WritingQuestionType.allCases.filter { taskNumber == nil || $0.isTask1 == (taskNumber == 1) }) {
                        Text($0.title).tag(Optional($0))
                    }
                }
                MolaSelectionRow("完成状态", value: status.title, selection: $status) {
                    ForEach(TestListFilter.allCases) { Text($0.title).tag($0) }
                }
            }
        }
    }

    @ViewBuilder private var taskOptions: some View {
        Text("全部").tag(nil as Int?)
        Text("Task 1").tag(Optional(1))
        Text("Task 2").tag(Optional(2))
    }

    private var filterCount: Int { [type != nil, status != .all].filter { $0 }.count }

    private var tasks: [WritingTask] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return WritingCatalog.tasks.filter { task in
            let active = store.state.writing.timedDraft(for: task) != nil
            let completed = store.state.writing.attempts.contains { $0.task.id == task.id && !$0.isRevision }
            return (taskNumber == nil || task.isTask1 == (taskNumber == 1))
                && (type == nil || task.type == type) && status.includes(active: active, completed: completed)
                && (term.isEmpty || task.title.localizedStandardContains(term) || task.situation.localizedStandardContains(term)
                    || task.instruction.localizedStandardContains(term))
        }
    }

    private func statusText(_ task: WritingTask) -> String {
        if store.state.writing.timedDraft(for: task) != nil { return "进行中" }
        if store.state.writing.attempts.contains(where: { $0.task.id == task.id && !$0.isRevision }) { return "有结果" }
        return "可离线"
    }
}

enum TestListFilter: String, CaseIterable, Identifiable {
    case all, unfinished, completed, available

    var id: Self { self }

    var title: String {
        switch self {
        case .all: "全部状态"
        case .unfinished: "进行中"
        case .completed: "有结果"
        case .available: "待测试"
        }
    }

    func includes(active: Bool, completed: Bool) -> Bool {
        switch self {
        case .all: return true
        case .unfinished: return active
        case .completed: return completed
        case .available: return !active && !completed
        }
    }
}

struct WritingTaskDetail: View {
    let store: StudyStore
    let task: WritingTask

    @State private var runID: UUID?
    @State private var issue: String?

    var body: some View {
        MolaScreen(title: task.title, subtitle: "写作测试 · \(task.taskLabel)", section: .writing) {
            WritingQuestionCard(task: task)
            MolaCard {
                LabeledContent("题型", value: task.type.title)
                LabeledContent("时间限制", value: "\(task.timeLimit / 60) 分钟")
                LabeledContent("字数要求", value: "至少 \(task.minimumWords) 个英文词")
                Divider()
                Text("开始后持续计时，正文和提纲自动保存，到时提交。交卷后可自评并另写修订稿。")
                    .font(.footnote).foregroundStyle(MolaTheme.muted)
            }
            .font(.subheadline)
            MolaButton(active == nil ? "确认并开始写作测试" : "打开写作草稿", icon: "timer") { open() }
                .accessibilityIdentifier("writing.start")
            WritingModelEssayCard(store: store, task: task, title: "学习参考范文")
            if let latest {
                NavigationLink {
                    WritingResultView(store: store, attemptID: latest.id)
                } label: {
                    MolaActionLabel("查看上次作答", icon: "clock")
                }
                .buttonStyle(MolaActionStyle(prominent: false))
            }
            LearningInlineIssue(error: issue)
        }
        .navigationDestination(item: $runID) { id in WritingSession(store: store, id: id) }
    }

    private var active: WritingDraft? { store.state.writing.timedDraft(for: task) }
    private var latest: WritingAttempt? { store.state.writing.attempts.last { $0.task.id == task.id && !$0.isRevision } }

    private func open() {
        do {
            if let active, active.remaining(at: .now) == 0 {
                try WritingUseCases.submit(id: active.id, in: store)
                runID = active.id
            } else {
                runID = try WritingUseCases.open(task, in: store)
            }
        } catch { issue = error.localizedDescription }
    }
}

struct WritingQuestionCard: View {
    let task: WritingTask
    private var wordRequirement: String { "Write at least \(task.minimumWords) words." }

    var body: some View {
        MolaCard(tint: MolaTheme.pale) {
            Text(task.situation)
                .font(.body)
            if task.instruction != wordRequirement && !task.situation.contains(task.instruction) {
                Text(task.instruction).font(.headline)
            }
            if let context = task.context {
                if let image = context.imageName {
                    LearningQuestionContextView(context: LearningQuestionContext(text: "", imageName: image))
                    if !context.text.isEmpty {
                        DisclosureGroup {
                            LearningQuestionContextView(context: LearningQuestionContext(text: context.text))
                        } label: {
                            Label("图表文字与数据", systemImage: "text.alignleft")
                                .font(.subheadline.weight(.semibold))
                        }
                        .tint(MolaTheme.link)
                    }
                } else {
                    LearningQuestionContextView(context: context)
                }
            }
            if !task.situation.contains(wordRequirement) {
                Text(wordRequirement).font(.footnote).foregroundStyle(MolaTheme.muted)
            }
        }
        .environment(\.locale, Locale(identifier: "en"))
    }
}
