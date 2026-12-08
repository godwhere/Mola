import SwiftUI

struct LessonFlow: View {
    let store: StudyStore
    let runID: UUID
    var onContinueToWords: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    var body: some View {
        if let run = store.state.learning.lessonRun(id: runID), let lesson = LearningCatalog.lesson(id: run.catalogID) {
            if run.stage == .finish || run.stage == .goal {
                MolaScreen(title: title(run, lesson: lesson), subtitle: subtitle(run), section: .listening) {
                    if run.stage == .finish { completion(run, lesson: lesson) }
                    else { stageContent(run, lesson: lesson) }
                    LearningInlineIssue(error: error)
                }
            } else {
                ListeningWorksheet(title: title(run, lesson: lesson), questions: run.stageQuestions,
                                   answers: run.draftAnswers, initialIndex: run.cursor ?? 0, player: audio(run)) {
                    Text(subtitle(run)).font(.subheadline.weight(.semibold)).foregroundStyle(MolaTheme.muted)
                    stageContent(run, lesson: lesson)
                    LearningInlineIssue(error: error)
                }
                .id(run.step)
            }
        } else {
            MolaScreen(title: "短听力", section: .listening) {
                LearningEmptyCard(title: "这节短听力暂时不可用", message: "返回短听力列表可以选其他任务。")
            }
        }
    }

    private func title(_ run: LessonRun, lesson: ListeningLesson) -> String {
        if run.stage == .finish { return "本次学习完成" }
        return run.skill == .correction ? "听懂改口" : lesson.title
    }

    private func subtitle(_ run: LessonRun) -> String {
        if run.stage == .finish { return "短听力 · \(run.skill.label)" }
        let step = switch (run.skill, run.stage) {
        case (.mixed, .firstAttempt): "独立复测"
        case (_, .spotChange) where run.skill != .correction: "回听与讲解"
        default: run.stage.label
        }
        return "步骤 \(run.visibleStep) / \(run.numberOfSteps) · \(step)"
    }

    @ViewBuilder
    private func stageContent(_ run: LessonRun, lesson: ListeningLesson) -> some View {
        switch run.stage {
        case .goal:
            MolaCard(tint: MolaTheme.pale) {
                VStack(alignment: .leading, spacing: 14) {
                    MolaBrandSymbol(size: 82).accessibilityHidden(true)
                    Text(lesson.objective)
                        .font(.title2.bold()).foregroundStyle(MolaTheme.primaryText)
                    Text(run.skill == .mixed ? "\(lesson.primary.questions.count) 题，只播放一次，一起提交后可回听解析。"
                         : "听音频后答题，再看讲解。最后用另一段音频检验。")
                        .font(.subheadline).foregroundStyle(MolaTheme.muted)
                }
            }
            MolaButton(run.skill == .mixed ? "开始复测" : "开始听第一段", action: advance)
                .accessibilityIdentifier("lesson.advance")
        case .firstAttempt where run.skill == .mixed:
            combinedAttempt(run)
        case .spotChange where run.skill != .correction:
            transcript(run.currentMaterial)
            MolaCard(tint: MolaTheme.pale) {
                Text(lesson.guidance).font(.subheadline).foregroundStyle(MolaTheme.primaryText)
            }
            MolaButton("用新材料试一试", action: advance)
                .accessibilityIdentifier("lesson.advance")
        case .firstAttempt, .spotChange, .explain, .transfer:
            attemptStage(run, lesson: lesson)
        case .finish:
            EmptyView()
        }
    }

    @ViewBuilder
    private func completion(_ run: LessonRun, lesson: ListeningLesson) -> some View {
        LessonRecap(store: store, runID: runID)
        if let onContinueToWords {
            let words = DailyLearningUseCases.plan(in: store.state, at: .now).words
            if words.completed == nil && words.canPractice {
                MolaButton("接着学词", action: onContinueToWords)
                    .accessibilityIdentifier("daily.continueToWords")
                MolaSecondaryButton("今天到这") { dismiss() }
                    .accessibilityIdentifier("daily.finishForToday")
            } else {
                MolaButton("今天到这") { dismiss() }
                    .accessibilityIdentifier("daily.finishForToday")
            }
        } else {
            professionalCompletionActions(lesson)
        }
        if lesson.skill == .mixed {
            Text("逐题解析").font(.headline).foregroundStyle(MolaTheme.primaryText)
            ForEach(store.state.learning.attempts.filter { $0.runID == runID }) { attempt in
                NavigationLink {
                    ListeningAnalysis(store: store, attempt: attempt)
                } label: {
                    MolaRow(attempt.question.prompt, subtitle: attempt.question.displayAnswer(attempt.answer),
                            icon: attempt.correct ? "checkmark.circle" : "lightbulb")
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func professionalCompletionActions(_ lesson: ListeningLesson) -> some View {
        MolaButton("完成本次学习") { dismiss() }
            .accessibilityIdentifier("shortListening.finish")
        if let test = LearningCatalog.listeningTests.first(where: { $0.rules.skills.contains(lesson.skill) }) {
            NavigationLink {
                AnyView(ListeningMaterialDetail(store: store, test: test))
            } label: {
                MolaActionLabel("去做相关测试", icon: "headphones")
            }
            .buttonStyle(MolaActionStyle(prominent: false))
        }
        NavigationLink {
            AnyView(FavoritesHome(store: store))
        } label: {
            MolaActionLabel("查看收藏", icon: "bookmark")
        }
        .buttonStyle(MolaActionStyle(prominent: false))
        .accessibilityIdentifier("lesson.favorites")
    }

    @ViewBuilder
    private func combinedAttempt(_ run: LessonRun) -> some View {
        let questions = run.stageQuestions
        let exposed = store.state.learning.seenOutsideRun(run.primary, runID: run.id)
        if exposed { LearningTag("已接触 · 可复练") }
        ForEach(Array(questions.enumerated()), id: \.element.id) { index, question in
            LearningAnswerEntry(question: question, number: index + 1, previous: index > 0 ? questions[index - 1] : nil,
                                selection: draft(question.id))
                .id(question.id)
        }
        let pending = questions.filter { run.draftAnswers[$0.id]?.hasContent != true }.count
        if pending > 0 {
            Text("还有 \(pending) 题未作答").font(.footnote).foregroundStyle(MolaTheme.muted)
        }
        MolaButton("提交复测答案", action: submitCombined)
            .disabled(pending > 0)
            .accessibilityIdentifier("lesson.submitCombined")
    }

    @ViewBuilder
    private func attemptStage(_ run: LessonRun, lesson: ListeningLesson) -> some View {
        let stage = run.stage
        let support = run.assistance[run.step, default: StudyAssistance()]
        let stageAnswered = run.stageQuestions.allSatisfy { run.attemptIDs[$0.id] != nil }

        if stage == .transfer {
            let seen = run.transferPreviouslySeen || store.state.learning.seenOutsideRun(run.transfer, runID: run.id)
            LearningTag(seen ? "已接触 · 可复练" : "新材料 · 独立作答")
        }
        if support.openedTranscript {
            transcript(run.currentMaterial)
        } else if stage == .firstAttempt && !stageAnswered {
            Button {
                perform { try supportAction(.viewTranscript) }
            } label: {
                Label("显示原文辅助", systemImage: "text.bubble").font(.footnote.weight(.semibold)).frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .foregroundStyle(MolaTheme.link)
        }

        if stage == .spotChange && !stageAnswered {
            if support.usedHint {
                MolaCard(tint: MolaTheme.pale) {
                    Text(lesson.guidance)
                        .font(.subheadline).foregroundStyle(MolaTheme.primaryText)
                }
            } else {
                Button {
                    perform { try supportAction(.hint) }
                } label: {
                    Label("显示提示", systemImage: "lightbulb").font(.footnote.weight(.semibold)).frame(minHeight: 44)
                }
                .buttonStyle(.plain).foregroundStyle(MolaTheme.link)
            }
        }

        let questions = run.stageQuestions
        ForEach(Array(questions.enumerated()), id: \.element.id) { index, question in
            let result = store.state.learning.attempts.first { $0.id == run.attemptIDs[question.id] }
            VStack(alignment: .leading, spacing: 14) {
                LearningAnswerEntry(question: question, number: index + 1, previous: index > 0 ? questions[index - 1] : nil,
                                    selection: draft(question.id), enabled: result == nil)
                if let result {
                    MolaCard(tint: result.correct ? MolaTheme.pale : MolaTheme.peach) {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(result.correct ? "答对了" : "正确答案：\(question.correctAnswerLabel)",
                                  systemImage: result.correct ? "checkmark.circle.fill" : "lightbulb")
                                .font(.subheadline.weight(.semibold)).foregroundStyle(MolaTheme.primaryText)
                            Text(question.explanation).font(.footnote).foregroundStyle(MolaTheme.muted)
                        }
                    }
                    .accessibilityIdentifier("lesson.result")
                } else {
                    MolaButton("检查答案") { submit(question.id) }
                        .disabled(!(run.draftAnswers[question.id]?.hasContent ?? false))
                        .accessibilityIdentifier("lesson.checkAnswer.\(question.id)")
                }
            }
            .id(question.id)
        }

        if stageAnswered {
            MolaButton(stage == .transfer ? "结束这节短听力" : "继续", action: advance)
                .accessibilityIdentifier("lesson.advance")
        }
    }

    private func audio(_ run: LessonRun) -> ListeningAudioControls {
        ListeningAudioControls(
            material: run.currentMaterial,
            compact: true,
            strict: run.strictPlayback,
            playbackUsed: run.assistance[run.step]?.playCount ?? 0 > 0,
            willPlay: { try supportAction(.play) }
        )
    }

    private func transcript(_ material: ListeningMaterial) -> some View {
        MolaCard(tint: MolaTheme.pale) {
            VStack(alignment: .leading, spacing: 8) {
                Text("音频原文").font(.caption.weight(.semibold)).foregroundStyle(MolaTheme.muted)
                Text(material.transcript)
                    .font(.subheadline).foregroundStyle(MolaTheme.primaryText)
                    .environment(\.locale, Locale(identifier: "en"))
            }
        }
    }

    private func draft(_ questionID: String) -> Binding<LearningAnswer?> {
        Binding {
            store.state.learning.lessonRun(id: runID)?.draftAnswers[questionID]
        } set: { answer in
            perform {
                try store.update { state in
                    try state.learning.saveLessonDraft(answer, questionID: questionID, runID: runID)
                }
            }
        }
    }

    private func supportAction(_ action: ListeningAction) throws {
        try store.update { state in try state.learning.applyLessonSupport(action, runID: runID, at: .now) }
    }

    private func submit(_ questionID: String) {
        perform {
            try store.update { state in
                try state.learning.submitLessonQuestion(questionID: questionID, runID: runID, profileID: state.profile.id, at: .now)
            }
        }
    }

    private func advance() {
        perform {
            let now = Date.now
            try store.update { state in
                let completion = try state.learning.advanceLesson(
                    runID: runID, profileID: state.profile.id, timeZoneID: state.profile.schedule(at: now).timeZoneID, at: now
                )
                record(completion, in: &state)
            }
        }
    }

    private func submitCombined() {
        perform {
            let now = Date.now
            try store.update { state in
                let completion = try state.learning.submitCombinedLesson(
                    runID: runID, profileID: state.profile.id, timeZoneID: state.profile.schedule(at: now).timeZoneID, at: now
                )
                record(completion, in: &state)
            }
        }
    }

    private func record(_ completion: LessonCompletion?, in state: inout StudyState) {
        guard let completion, !state.activity.contains(where: { $0.id == completion.id }) else { return }
        let earned = state.learning.rewards.first { $0.completionID == completion.id }?.experience ?? 0
        let title = LearningCatalog.lesson(id: completion.lessonID)?.title ?? LearningCatalog.lessonTitle
        state.activity.append(StudyActivity(
            id: completion.id, kind: .lesson, title: title,
            detail: earned == 0 ? "短听力复练已完成" : "短听力已完成 · +\(earned) XP", date: completion.date, context: .learning
        ))
    }

    private func perform(_ action: () throws -> Void) {
        do { try action(); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

struct LessonRecap: View {
    let store: StudyStore
    let runID: UUID

    var body: some View {
        VStack(spacing: 12) {
            MolaBrandSymbol(size: 100).accessibilityHidden(true)
            Text(lesson?.title ?? LearningCatalog.lessonTitle).font(.title2.bold()).foregroundStyle(MolaTheme.primaryText)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)

        HStack(spacing: 9) {
            if lesson?.skill == .mixed {
                LearningMetric(value: "\(attempts.filter(\.correct).count) / \(attempts.count)", title: "答对题目")
            } else {
                LearningMetric(value: outcome(attempts.first), title: "起始作答")
                LearningMetric(value: outcome(transfer), title: "检验作答")
            }
            LearningMetric(value: earned > 0 ? "+\(earned)" : "0", title: "学习经验 XP")
        }
        MolaCard(tint: MolaTheme.pale) {
            VStack(alignment: .leading, spacing: 8) {
                Text("下次要记住").font(.headline)
                if let lesson {
                    Text(lesson.guidance).font(.subheadline).foregroundStyle(MolaTheme.muted)
                }
                if let transfer { Label(transfer.evidence.label, systemImage: "headphones").font(.footnote) }
                if lesson?.skill == .mixed, let first = attempts.first {
                    Label(first.evidence.label, systemImage: "headphones").font(.footnote)
                }
                if attempts.contains(where: { $0.assistance.usedHint || $0.assistance.openedTranscript }) {
                    Label("本次练习使用了讲解辅助", systemImage: "lightbulb").font(.footnote)
                }
                Label("本次练习已记录", systemImage: "checkmark").font(.footnote)
            }
            .foregroundStyle(MolaTheme.primaryText)
        }
    }

    private var earned: Int { store.state.learning.rewards.first { $0.completionID == runID }?.experience ?? 0 }
    private var attempts: [LearningAttempt] { store.state.learning.attempts.filter { $0.runID == runID } }
    private var transfer: LearningAttempt? { attempts.first { $0.material.id != attempts.first?.material.id } }
    private var lesson: ListeningLesson? {
        store.state.learning.completions.first { $0.id == runID }.flatMap { LearningCatalog.lesson(id: $0.lessonID) }
    }

    private func outcome(_ attempt: LearningAttempt?) -> String {
        guard let attempt else { return "—" }
        return attempt.correct ? "答对" : "需巩固"
    }
}
