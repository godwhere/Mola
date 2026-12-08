import SwiftUI

struct GrammarHome: View {
    let store: StudyStore

    @State private var search = ""
    @State private var editingSearch = false
    @State private var difficulty: GrammarDifficulty?
    @State private var collapsed: Set<GrammarCategory> = []
    @State private var runID: UUID?
    @State private var issue: String?

    var body: some View {
        let lessons = GrammarCatalog.matching(search: search, difficulty: difficulty)
        let sections = Dictionary(grouping: lessons, by: \.category)
        return MolaListScreen(title: "语法", section: .grammar, hidesHeading: true) {
            if !editingSearch { Section { FoundationDirectoryHeading(title: "语法") } }
            Section {
                MolaDirectorySearchBar(prompt: "搜索知识点或用法", identifier: "grammar.search",
                                       text: $search, editing: $editingSearch) {
                    MolaCompactPicker("建议难度", value: difficulty?.title ?? "难度", selection: $difficulty) {
                        Text("全部难度").tag(Optional<GrammarDifficulty>.none)
                        ForEach(GrammarDifficulty.allCases) { level in Text(level.title).tag(Optional(level)) }
                    }
                    .accessibilityValue(difficulty?.title ?? "全部难度")
                }
            }
            if lessons.isEmpty {
                Section {
                    Text("没有匹配的知识点").foregroundStyle(MolaTheme.muted)
                    Button("清除搜索和筛选") {
                        search = ""
                        difficulty = nil
                    }
                }
            }
            ForEach(GrammarCategory.allCases) { category in
                if let categoryLessons = sections[category] {
                    Section {
                        if !collapsed.contains(category) {
                            ForEach(categoryLessons) { lesson in lessonButton(lesson) }
                        }
                    } header: {
                        Button {
                            if collapsed.contains(category) { collapsed.remove(category) }
                            else { collapsed.insert(category) }
                        } label: {
                            HStack {
                                Text(category.title)
                                Spacer()
                                Image(systemName: collapsed.contains(category) ? "chevron.right" : "chevron.down")
                                    .accessibilityHidden(true)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                        .accessibilityLabel(category.title)
                        .accessibilityValue(collapsed.contains(category) ? "已折叠" : "已展开")
                        .accessibilityHint("轻点展开或折叠课程")
                    }
                }
            }
            if let issue { LearningInlineIssue(error: issue) }
        }
        .modifier(FoundationDirectoryCover(title: "语法", image: "FoundationGrammarCover", editing: editingSearch))
        .onDisappear { MolaDirectorySearchField.finishEditing($editingSearch) }
        .modifier(MolaDirectorySearchNavigation(editing: editingSearch,
            title: search.isEmpty ? "搜索语法" : "\(lessons.count) 节语法", identifier: "grammar.finishSearch") {
            MolaDirectorySearchField.finishEditing($editingSearch)
        })
        .navigationDestination(item: $runID) { id in GrammarSession(store: store, runID: id) }
    }

    private func lessonButton(_ lesson: GrammarLesson) -> some View {
        Button {
            MolaDirectorySearchField.finishEditing($editingSearch)
            let drafts = store.state.grammar.runs.filter {
                $0.lesson.id == lesson.id && $0.completedAt == nil && $0.mode != .review
            }
            if let active = drafts.last(where: { $0.mode == .full }) ?? drafts.last {
                runID = active.id
                issue = nil
            } else {
                do { runID = try GrammarUseCases.open(lesson, in: store); issue = nil }
                catch { issue = error.localizedDescription }
            }
        } label: {
            Text(lesson.title)
                .font(.system(.headline, design: .serif))
                .foregroundStyle(MolaTheme.paperInk)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("grammar.lesson.\(lesson.id)")
    }
}

struct GrammarLessonDestination: View {
    let store: StudyStore
    let lessonID: String
    @State private var runID: UUID?
    @State private var issue: String?

    var body: some View {
        Group {
            if let runID { GrammarSession(store: store, runID: runID) }
            else {
                MolaScreen(title: "语法学习", section: .grammar) {
                    if issue == nil { ProgressView("正在打开知识点") }
                    LearningInlineIssue(error: issue)
                    if issue != nil { MolaButton("重试", action: open) }
                }
            }
        }
        .task { if runID == nil { open() } }
    }

    private func open() {
        do {
            guard let lesson = GrammarCatalog.lesson(id: lessonID) else { throw GrammarError.unavailable }
            runID = try GrammarUseCases.open(lesson, in: store)
            issue = nil
        } catch { issue = error.localizedDescription }
    }
}

struct GrammarActivityDetail: View {
    let store: StudyStore
    let activity: StudyActivity
    var body: some View { GrammarSession(store: store, runID: activity.id) }
}
