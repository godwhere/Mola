import SwiftUI

struct GrammarSession: View {
    let store: StudyStore
    let runID: UUID

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var issue: String?
    @State private var showsExplanation = false
    @State private var nextRunID: UUID?

    var body: some View {
        Group {
            if let run = store.state.grammar.run(id: runID) {
                Group {
                    if run.stage == .lesson {
                        introduction(run)
                    } else {
                        MolaScreen(title: run.lesson.title, subtitle: run.title, section: .grammar) {
                            switch run.stage {
                            case .questions:
                                if let question = run.currentQuestion { questionView(question, run: run) }
                            case .transfer: transfer(run)
                            case .completed: result(run)
                            case .lesson: EmptyView()
                            }
                            if run.completedAt == nil && run.mode != .review { mistakeAction(for: run.lesson) }
                            LearningInlineIssue(error: issue)
                        }
                    }
                }
                .sheet(isPresented: $showsExplanation) {
                    NavigationStack {
                        MolaScreen(title: "回看讲解", subtitle: run.lesson.title, section: .grammar) {
                            GrammarExplanation(lesson: run.lesson, compact: false, initiallyExpanded: true)
                        }
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showsExplanation = false } } }
                    }
                }
            } else {
                MolaScreen(title: "语法学习", section: .grammar) {
                    LearningEmptyCard(title: "记录暂不可用", message: "返回语法目录可以开始新的学习。")
                }
            }
        }
        .toolbar(.visible, for: .navigationBar)
        .navigationDestination(item: $nextRunID) { id in GrammarSession(store: store, runID: id) }
    }

    private func introduction(_ run: GrammarRun) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(run.lesson.category.title)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(MolaTheme.lavender, in: RoundedRectangle(cornerRadius: 5))
                    MolaPageHeading(title: run.lesson.title, subtitle: run.lesson.summary, section: .grammar)
                }
                GrammarExplanation(lesson: run.lesson, compact: run.mode == .short)
                if run.mode == .short {
                    NavigationLink {
                        GrammarLessonDestination(store: store, lessonID: run.lesson.id)
                    } label: {
                        Label("查看完整讲解", systemImage: "book")
                            .frame(minHeight: 44)
                    }
                }
                LearningInlineIssue(error: issue)
                if typeSize.isAccessibilitySize { introductionActions(run) }
            }
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20).padding(.vertical, 16)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !typeSize.isAccessibilitySize {
                introductionActions(run)
                    .frame(maxWidth: 560)
                    .padding(.horizontal, 20).padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(MolaTheme.paper)
            }
        }
        .foregroundStyle(MolaTheme.paperInk)
        .background(MolaTheme.paper.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(MolaTheme.paper, for: .navigationBar)
    }

    private func introductionActions(_ run: GrammarRun) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if run.mode != .review { mistakeAction(for: run.lesson) }
            Button {
                perform { try store.update { try $0.grammar.beginExercises(runID: runID) } }
            } label: {
                HStack {
                    Text("开始练习").font(.headline)
                    Spacer()
                    Image(systemName: "arrow.right").accessibilityHidden(true)
                }
                .foregroundStyle(MolaTheme.paper)
                .padding(.horizontal, 16).padding(.vertical, 9)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(MolaTheme.paperInk, in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .accessibilityHint("共 \(run.questionIDs.count) 道题")
            .accessibilityIdentifier("grammar.start")
        }
    }

    @ViewBuilder
    private func mistakeAction(for lesson: GrammarLesson) -> some View {
        let grammar = store.state.grammar
        let active = grammar.activeMistakeReview(for: lesson)
        let count = active.map { $0.questionIDs.count - $0.responses.count } ?? grammar.pendingMistakeIDs(for: lesson).count
        if count > 0 || active != nil {
            Button {
                perform { nextRunID = try GrammarUseCases.beginMistakeReview(for: lesson, in: store) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.counterclockwise").accessibilityHidden(true)
                    if active == nil { Text("重练本课错题（\(count)）") }
                    else if count > 0 { Text("打开错题重练（剩 \(count) 题）") }
                    else { Text("打开错题重练") }
                    Spacer()
                    Image(systemName: "chevron.forward").font(.caption).accessibilityHidden(true)
                }
                .foregroundStyle(MolaTheme.paperInk)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(MolaTheme.lavender.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("grammar.lesson.mistakes")
        }
    }

    private func questionView(_ question: GrammarQuestion, run: GrammarRun) -> some View {
        let response = run.response(for: question.id)
        let selection = response?.optionID ?? run.selections[question.id]
        return VStack(alignment: .leading, spacing: 14) {
            ProgressView(value: Double(run.questionIndex + 1), total: Double(run.questionIDs.count))
                .tint(MolaTheme.brand)
            Text("第 \(run.questionIndex + 1) / \(run.questionIDs.count) 题")
                .font(.caption).foregroundStyle(MolaTheme.muted)
            MolaCard(tint: MolaTheme.pale) {
                Text(question.prompt).font(.title3.bold())
                    .accessibilityIdentifier("grammar.question")
            }
            ForEach(question.options) { option in
                Button {
                    perform { try store.update { try $0.grammar.select(option.id, questionID: question.id, runID: runID) } }
                } label: {
                    HStack(spacing: 12) {
                        Text(option.text).multilineTextAlignment(.leading)
                        Spacer(minLength: 8)
                        Image(systemName: selection == option.id ? "checkmark.circle.fill" : "circle")
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(MolaTheme.ink)
                    .padding(14)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(selection == option.id ? MolaTheme.pale : MolaTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .disabled(response != nil)
                .accessibilityAddTraits(selection == option.id ? .isSelected : [])
                .accessibilityIdentifier("grammar.option.\(option.id)")
            }
            if let response {
                MolaCard(tint: response.optionID == question.correctOptionID ? MolaTheme.pale : MolaTheme.peach) {
                    Text(response.optionID == question.correctOptionID ? "回答正确" : "正确答案：\(question.correctAnswer)")
                        .font(.headline)
                    Text(question.explanation).font(.subheadline)
                    Text(response.assisted ? "本题使用了提示或回看讲解，已保留辅助记录。" : "首次答案已保存。")
                        .font(.caption).foregroundStyle(MolaTheme.muted)
                }
                .accessibilityIdentifier("grammar.feedback")
                MolaButton(run.questionIndex + 1 == run.questionIDs.count ? "试着用一句" : "下一题") {
                    perform { try store.update { try $0.grammar.advance(questionID: question.id, runID: runID) } }
                }
                .accessibilityIdentifier("grammar.next")
            } else {
                if run.hintQuestionIDs.contains(question.id) {
                    MolaCard(tint: MolaTheme.peach) { Text(question.hint).font(.subheadline) }
                } else {
                    MolaSecondaryButton("给我一个提示", icon: "lightbulb") {
                        perform { try store.update { try $0.grammar.useSupport(questionID: question.id, runID: runID, explanation: false) } }
                    }
                    .accessibilityIdentifier("grammar.hint")
                }
                MolaButton("核对答案") {
                    perform { try store.update { _ = try $0.grammar.submitAnswer(questionID: question.id, runID: runID, at: .now) } }
                }
                .disabled(selection == nil)
                .accessibilityIdentifier("grammar.check")
            }
            MolaSecondaryButton("回看讲解", icon: "book") {
                perform {
                    try store.update { try $0.grammar.useSupport(questionID: question.id, runID: runID, explanation: true) }
                    showsExplanation = true
                }
            }
            .accessibilityIdentifier("grammar.explanation")
        }
        .id(question.id)
    }

    private func transfer(_ run: GrammarRun) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            MolaCard(tint: MolaTheme.pale) {
                Text("试着用一句").font(.headline)
                Text(run.lesson.transferPrompt)
                Text("造句可选，内容自动保存。当前提供参考与自查，不自动判分。")
                    .font(.caption).foregroundStyle(MolaTheme.muted)
            }
            TextField("写下你的句子", text: Binding(
                get: { store.state.grammar.run(id: runID)?.transferText ?? "" },
                set: { value in perform { try store.update { try $0.grammar.saveTransfer(value, runID: runID) } } }
            ), axis: .vertical)
            .lineLimit(3...6)
            .textFieldStyle(.roundedBorder)
            .accessibilityIdentifier("grammar.transfer")
            if run.transferReferenceViewed {
                MolaCard {
                    Text("一个参考写法").font(.headline)
                    Text(run.lesson.transferExample)
                    Text(run.lesson.transferTranslation).font(.subheadline).foregroundStyle(MolaTheme.muted)
                    Text("对照规则检查结构；你的表达不必和参考句相同。")
                        .font(.caption).foregroundStyle(MolaTheme.muted)
                }
            } else {
                MolaSecondaryButton("查看参考与自查") {
                    perform { try store.update { try $0.grammar.showTransferReference(runID: runID) } }
                }
            }
            MolaButton("完成练习") { perform { try GrammarUseCases.finish(runID: runID, in: store) } }
                .accessibilityIdentifier("grammar.finish")
        }
    }

    private func result(_ run: GrammarRun) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            MolaCard(tint: MolaTheme.pale) {
                Text("完成本次\(run.title)").font(.title3.bold())
                Text("答对 \(run.correctCount) / \(run.questionIDs.count) · 独立答对 \(run.independentCorrectCount)")
                Text(run.needsReviewQuestionIDs.isEmpty ? "本次记录已保存。" : "可在本课重练错题和使用过提示的题目。")
                    .font(.subheadline).foregroundStyle(MolaTheme.muted)
            }
            mistakeAction(for: run.lesson)
            ForEach(run.questions) { question in
                MolaCard {
                    Text(question.prompt).font(.headline)
                    if let response = run.response(for: question.id) {
                        Text("首次选择：\(question.options.first { $0.id == response.optionID }?.text ?? "")")
                            .font(.subheadline)
                        Text(response.assisted ? "使用了辅助" : "未使用答题辅助")
                            .font(.caption).foregroundStyle(MolaTheme.muted)
                    }
                    Text("答案：\(question.correctAnswer)").font(.subheadline)
                    Text(question.explanation).font(.subheadline).foregroundStyle(MolaTheme.muted)
                }
            }
            if !run.transferText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                MolaCard {
                    Text("我的迁移表达 · 未自动评分").font(.headline)
                    Text(run.transferText)
                }
            }
            MolaButton("完成本次学习") { dismiss() }
            if run.mode == .short {
                NavigationLink {
                    GrammarLessonDestination(store: store, lessonID: run.lesson.id)
                } label: { MolaActionLabel("查看完整讲解", icon: "book") }
                .buttonStyle(MolaActionStyle(prominent: false))
            } else {
                MolaSecondaryButton(run.mode == .review ? "练习完整课程" : "再练一次") {
                    perform { nextRunID = try GrammarUseCases.open(run.lesson, in: store) }
                }
            }
        }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action(); issue = nil }
        catch { issue = error.localizedDescription }
    }
}
