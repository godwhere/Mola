import SwiftUI

struct DailyHome: View {
    let store: StudyStore

    @Environment(\.scenePhase) private var scenePhase
    @State private var date = Date.now
    @State private var path: [Destination] = []
    @State private var error: String?

    private enum Destination: Hashable {
        case vocabulary(UUID?)
        case reading(String, rereadID: UUID?)
        case listening(UUID)
    }

    var body: some View {
        NavigationStack(path: $path) {
            let plan = DailyLearningUseCases.plan(in: store.state, at: date)
            MolaScreen {
                summary(plan)
                if let primary = plan.primary { row(primary, in: plan, prominent: true) }
                ForEach(DailyPractice.allCases.filter { $0 != plan.primary }) { practice in
                    row(practice, in: plan, prominent: false)
                }
                LearningInlineIssue(error: error)
            }
            .navigationTitle(StudyTab.daily.title)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { difficultyMenu }
            }
            .navigationDestination(for: Destination.self, destination: destination)
            .task(id: scenePhase) {
                if scenePhase == .active { await refreshWhileActive() }
            }
        }
    }

    private func summary(_ plan: DailyLearningPlan) -> some View {
        MolaCard(tint: MolaTheme.pale) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                let title = plan.isComplete ? "今日计划已完成" : plan.completedCount == 0 ? "今日计划" : "今天已学"
                Text(title)
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("daily.status")
                Spacer(minLength: 0)
                Text("\(plan.completedCount)/\(plan.target)")
                    .font(.title3.monospacedDigit().weight(.semibold))
                    .accessibilityIdentifier("daily.progress")
            }
            ProgressView(value: Double(plan.completedCount), total: Double(plan.target))
                .tint(MolaTheme.brand)
                .accessibilityHidden(true)
            if !plan.isComplete {
                Text(plan.target == 2 ? "学一组单词，再读文章或做短听力 · 约 10 分钟" : "读一篇文章或做一节短听力")
                    .font(.subheadline).foregroundStyle(MolaTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func row(_ practice: DailyPractice, in plan: DailyLearningPlan, prominent: Bool) -> some View {
        switch practice {
        case .vocabulary:
            let words = plan.words
            let action = words.active == nil ? "开始学词" : "继续学词"
            let subtitle = if let group = words.active {
                "继续第 \(group.cardIndex + 1)/\(group.cardCount) 张词卡" + (words.completed == nil ? "" : "\n今天已学完一组")
            } else if let group = words.completed {
                "已完成一组 · \(group.cardCount) 个用法"
            } else if words.canPractice {
                "复习 \(words.reviewCount) 个用法，学 \(words.newCount) 个新用法 · 约 3 分钟"
            } else {
                "当前没有可安排的词卡"
            }
            practiceRow(.vocabulary, title: "学单词", subtitle: subtitle, action: action, section: .vocabulary,
                        completed: words.completed != nil, prominent: prominent, enabled: words.canPractice || words.completed != nil)
        case .reading:
            if let reading = plan.reading {
                let action = if let progress = reading.progress, progress.completedAt == nil {
                    "继续读第 \(progress.paragraphIndex + 1) 段"
                } else {
                    reading.isReread ? "开始重读" : "开始阅读"
                }
                let article = reading.article
                let details = "\(article.difficulty.rawValue) · \(article.paragraphs.count) 段 · 约 5 分钟"
                let status = readingStatus(reading, completed: plan.completedReading, action: action)
                practiceRow(.reading, title: "读文章", subtitle: "\(article.title)\n\(details)\(status)",
                            action: action, section: .articles, completed: plan.completedReading != nil, prominent: prominent)
            }
        case .listening:
            if let listening = plan.listening {
                let lesson = listening.lesson
                let action = listening.active == nil ? (listening.isRepeat ? "开始复练" : "开始听力") : "继续听力"
                let details = lesson.skill == .mixed ? "\(lesson.primary.questions.count) 题 · 单次播放" : "约 \(lesson.minutes) 分钟"
                let status = listeningStatus(listening, completed: plan.completedListening)
                practiceRow(.listening, title: "练听力", subtitle: "\(lesson.title)\n\(details)\(status)",
                            action: action, section: .listening, completed: plan.completedListening != nil, prominent: prominent)
            }
        }
    }

    private func readingStatus(_ reading: DailyLearningPlan.Reading, completed: ArticleProgress?, action: String) -> String {
        var lines: [String] = []
        if reading.isReread { lines.append("重读") }
        if let progress = reading.progress, progress.completedAt == nil { lines.append(action) }
        if let completed {
            lines.append(completed.id == reading.progress?.id ? "今日已读" : "今日已读 · \(completed.article.title)")
        }
        return lines.isEmpty ? "" : "\n" + lines.joined(separator: " · ")
    }

    private func listeningStatus(_ listening: DailyLearningPlan.Listening, completed: LessonCompletion?) -> String {
        var lines: [String] = []
        if listening.isRepeat { lines.append("复练") }
        if let run = listening.active {
            lines.append("继续第 \(run.visibleStep) / \(run.numberOfSteps) 步")
        }
        if let completed {
            let title = LearningCatalog.lesson(id: completed.lessonID)?.title ?? "短听力"
            lines.append(listening.completion?.id == completed.id ? "今日已完成" : "今日已完成 · \(title)")
        }
        return lines.isEmpty ? "" : "\n" + lines.joined(separator: " · ")
    }

    @ViewBuilder
    private func practiceRow(_ practice: DailyPractice, title: String, subtitle: String, action: String,
                             section: MolaSection, completed: Bool, prominent: Bool, enabled: Bool = true) -> some View {
        let id = "daily." + practice.rawValue
        let icon = completed ? "checkmark.circle.fill" : section.icon
        if prominent {
            MolaCard {
                MolaRow(title, subtitle: subtitle, icon: icon, showsChevron: false, section: section)
                MolaButton(action) { open(practice) }
                    .accessibilityIdentifier(id)
            }
        } else {
            Button { open(practice) } label: {
                MolaCard {
                    MolaRow(title, subtitle: subtitle, icon: icon, showsChevron: enabled, section: section)
                }
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .accessibilityIdentifier(id)
        }
    }

    private var difficultyMenu: some View {
        let difficulty = store.state.daily.readingDifficulty ?? .a2
        return Menu {
            ForEach(ArticleDifficulty.allCases) { level in
                Button {
                    do {
                        date = .now
                        try DailyLearningUseCases.changeReadingDifficulty(level, in: store, at: date)
                        error = nil
                    } catch { self.error = error.localizedDescription }
                } label: {
                    if level == difficulty { Label(level.rawValue, systemImage: "checkmark") }
                    else { Text(level.rawValue) }
                }
                .accessibilityIdentifier("daily.difficulty.\(level.rawValue)")
            }
        } label: {
            Label("阅读难度", systemImage: "slider.horizontal.3")
        }
        .accessibilityValue(difficulty.rawValue)
        .accessibilityIdentifier("daily.difficulty")
    }

    private func refreshWhileActive() async {
        while !Task.isCancelled {
            date = .now
            let day = DailyLearningUseCases.day(for: store.state.profile, at: date)
            if store.state.daily.selection?.dayStart != day.start {
                do {
                    try DailyLearningUseCases.prepare(in: store, at: date)
                    error = nil
                } catch { self.error = error.localizedDescription }
            }
            do { try await Task.sleep(for: .seconds(min(60, max(0.1, day.end.timeIntervalSinceNow)))) }
            catch { return }
        }
    }

    private func open(_ practice: DailyPractice) {
        date = .now
        do {
            try DailyLearningUseCases.prepare(in: store, at: date)
            let plan = DailyLearningUseCases.plan(in: store.state, at: date)
            switch practice {
            case .vocabulary:
                guard plan.words.completed != nil || plan.words.canPractice else { return }
                path = [.vocabulary(plan.words.active?.id ?? plan.words.completed?.id)]
            case .reading:
                guard let reading = plan.reading else { return }
                var rereadID = reading.rereadID
                if reading.isReread, rereadID == nil {
                    rereadID = try ArticleUseCases.startReread(reading.article, in: store, date: date)
                }
                path = [.reading(reading.article.key, rereadID: rereadID)]
            case .listening:
                guard let listening = plan.listening else { return }
                let id: UUID
                if let existing = listening.active?.id ?? listening.completion?.id {
                    id = existing
                } else {
                    var opened = UUID()
                    try store.update { state in
                        opened = state.learning.startLesson(listening.lesson, at: date, repeatCompleted: true)
                    }
                    id = opened
                }
                path = [.listening(id)]
            }
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    @ViewBuilder
    private func destination(_ destination: Destination) -> some View {
        switch destination {
        case let .vocabulary(id):
            VocabularyHome(store: store, allowExtraNew: false, initialSessionID: id)
        case let .reading(key, rereadID):
            if let article = ArticleCatalog.articles.first(where: { $0.key == key })
                ?? (store.state.articles.progress + store.state.articles.rereads).first(where: { $0.article.key == key })?.article {
                ArticleDetail(store: store, article: article, rereadID: rereadID)
            }
        case let .listening(id):
            if store.state.learning.lessonRun(id: id) != nil {
                LessonFlow(store: store, runID: id, onContinueToWords: { path = [.vocabulary(nil)] })
            } else if let activity = store.state.activity.first(where: { $0.id == id && $0.kind == .lesson }) {
                LearningActivityDetail(store: store, activity: activity)
            } else if let completion = store.state.learning.completions.first(where: { $0.id == id }) {
                MolaScreen(title: LearningCatalog.lesson(id: completion.lessonID)?.title, section: .listening) {
                    LessonRecap(store: store, runID: id)
                }
            }
        }
    }
}
