import SwiftUI

struct ShortListeningHome: View {
    let store: StudyStore

    @State private var lessonID: UUID?
    @State private var error: String?

    var body: some View {
        MolaListScreen(title: "短听力", section: .listening) {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(LearningCatalog.unitTitle).font(.headline).foregroundStyle(MolaTheme.primaryText)
                    Text("5 节微课与 1 组综合复测").font(.subheadline).foregroundStyle(MolaTheme.muted)
                    ProgressView(value: Double(completed.count), total: Double(LearningCatalog.lessons.count))
                        .tint(MolaTheme.link)
                        .accessibilityLabel("已完成 \(completed.count) 个短听力任务")
                }.padding(.vertical, 4)
                if let recommended {
                    Button { start(recommended) } label: {
                        MolaRow(buttonTitle(recommended), icon: "play.circle")
                    }
                    .accessibilityIdentifier("learn.startLesson")
                }
            } header: {
                Text("学习进度")
            } footer: {
                Text("听一小段，练一个小目标")
            }

            Section("按主题学习") {
                ForEach(LearningCatalog.lessons) { lesson in
                    Button { start(lesson) } label: {
                        MolaRow(
                            lesson.skill.label, subtitle: lesson.title,
                            icon: completed.contains(lesson.id) ? "checkmark.circle.fill" : "headphones",
                            detail: status(lesson)
                        )
                    }
                    .accessibilityIdentifier("shortListening.lesson.\(lesson.skill.rawValue)")
                }
            }

            Section("收藏") {
                NavigationLink {
                    FavoritesHome(store: store)
                } label: {
                    MolaRow("查看收藏", icon: "bookmark", showsChevron: false)
                }
                .accessibilityIdentifier("shortListening.favorites")
            }
            if let error { Section { LearningInlineIssue(error: error) } }
        }
        .navigationDestination(item: $lessonID) { id in
            LessonFlow(store: store, runID: id)
        }
    }

    private var completed: Set<String> {
        Set(store.state.learning.completions.map(\.lessonID)).intersection(Set(LearningCatalog.lessons.map(\.id)))
    }

    private var recommended: ListeningLesson? {
        if let active = store.state.learning.latestUnfinishedLesson { return LearningCatalog.lesson(id: active.catalogID) }
        return LearningCatalog.lessons.first { !completed.contains($0.id) } ?? LearningCatalog.lessons.last
    }

    private func buttonTitle(_ lesson: ListeningLesson) -> String {
        if status(lesson) == "进行中" { return "打开「\(lesson.skill.label)」" }
        return completed.contains(lesson.id) ? "复练「\(lesson.skill.label)」" : "开始「\(lesson.skill.label)」"
    }

    private func status(_ lesson: ListeningLesson) -> String {
        if let run = store.state.learning.lessonRun(for: lesson.id), run.completedAt == nil { return "进行中" }
        return completed.contains(lesson.id) ? "已完成" : "约 \(lesson.minutes) 分钟"
    }

    private func start(_ lesson: ListeningLesson) {
        do {
            var id: UUID?
            try store.update { state in id = state.learning.startLesson(lesson, at: .now, repeatCompleted: true) }
            lessonID = id
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
