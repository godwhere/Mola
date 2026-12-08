import SwiftUI

struct WritingActivityDetail: View {
    let store: StudyStore
    let activity: StudyActivity

    var body: some View {
        WritingResultView(store: store, attemptID: activity.id)
    }
}

struct WritingResultView: View {
    let store: StudyStore
    let attemptID: UUID

    @State private var showDraft = false
    @State private var showReference = false
    @State private var revisionID: UUID?
    @State private var issue: String?

    var body: some View {
        if let attempt {
            MolaScreen(title: attempt.isRevision ? "写作修订对比" : "写作结果与自评", subtitle: attempt.task.title, section: .writing) {
                summary(attempt)
                WritingQuestionCard(task: attempt.task)
                if let original = original(for: attempt) {
                    essay(original.input, heading: "首次提交")
                    essay(attempt.input, heading: "本次修订")
                } else {
                    DisclosureGroup("查看提交的稿件", isExpanded: $showDraft) {
                        essay(attempt.input, heading: "原始作答")
                    }
                    .font(.headline)
                }
                WritingModelEssayCard(store: store, task: attempt.task, title: "对照参考范文")
                WritingReviewCard(store: store, attempt: attempt)
                    .id(attempt.id)
                if attempt.input.hasEssay && !attempt.task.isTask1 {
                    ManagedAssessmentLink(draft: ManagedAssessmentDraft(writing: attempt))
                }
                if store.state.writing.timedDraft(for: attempt.task) == nil {
                    DisclosureGroup("查看写作思路", isExpanded: $showReference) {
                        reference(attempt.task)
                    }
                    .font(.headline)
                    .accessibilityIdentifier("writing.reference")
                }

                if !attempt.isRevision {
                    MolaButton("按自评写修订稿", icon: "pencil") { openRevision(of: attempt) }
                    if let revised = store.state.writing.attempts.last(where: { $0.previousID == attempt.id }) {
                        NavigationLink {
                            AnyView(WritingResultView(store: store, attemptID: revised.id))
                        } label: {
                            MolaRow("查看修订对比", icon: "doc.on.doc")
                        }
                        .buttonStyle(.plain)
                    }
                }
                NavigationLink {
                    AnyView(VocabularyHome(store: store))
                } label: {
                    MolaRow("练习词汇与表达", icon: "text.book.closed")
                }
                .buttonStyle(.plain)
                LearningInlineIssue(error: issue)
            }
            .navigationDestination(item: $revisionID) { id in
                AnyView(WritingSession(store: store, id: id))
            }
        } else {
            MolaScreen(title: "写作结果与自评", section: .writing) {
                LearningEmptyCard(title: "找不到提交记录", message: "可从写作测试重新作答。")
            }
        }
    }

    private var attempt: WritingAttempt? { store.state.writing.attempts.first { $0.id == attemptID } }

    private func original(for attempt: WritingAttempt) -> WritingAttempt? {
        store.state.writing.attempts.first { $0.id == attempt.previousID }
    }

    private func summary(_ attempt: WritingAttempt) -> some View {
        MolaCard(tint: MolaTheme.peach) {
            Label(attempt.isRevision ? "修订稿已保存" : attempt.finish.title, systemImage: "doc.text")
                .font(.headline)
            LabeledContent("作答词数", value: "\(attempt.wordCount) 词")
            LabeledContent("正文段落", value: "\(attempt.input.paragraphs) 段")
            LabeledContent("作答用时", value: timeLabel(attempt.elapsed))
            Text(attempt.wordCount >= attempt.task.minimumWords ? "已达到本题字数要求，可继续对照题目。" : "低于本题的 \(attempt.task.minimumWords) 词要求。")
                .foregroundStyle(MolaTheme.muted)
            if attempt.finish == .clockChanged {
                Text("设备时间变化时已保留稿件，请在复盘中查看。")
                    .foregroundStyle(MolaTheme.warning)
            }
        }
        .font(.subheadline)
    }

    private func essay(_ input: WritingInput, heading: String) -> some View {
        MolaCard {
            Text(heading).font(.headline)
            Text(input.hasEssay ? input.essay : "本次没有正文。")
                .font(.body)
                .textSelection(.enabled)
            if !input.outline.isEmpty {
                Divider()
                Text("保存的提纲").font(.headline)
                Text(input.outline).font(.subheadline).textSelection(.enabled)
            }
        }
    }

    private func reference(_ task: WritingTask) -> some View {
        MolaCard {
            ForEach(task.exampleOutline, id: \.self) { point in
                Label(point, systemImage: "circle.fill").font(.subheadline)
            }
            if WritingModelEssayCatalog.essay(for: task) == nil && task.hasReferenceParagraph {
                Divider()
                Text("原题示例").font(.headline)
                Text(task.exampleParagraph).font(.body).textSelection(.enabled)
            }
        }
    }

    private func timeLabel(_ elapsed: TimeInterval) -> String {
        let seconds = Int(min(elapsed, 999_999).rounded(.down))
        return "\(seconds / 60) 分 \(seconds % 60) 秒"
    }

    private func openRevision(of attempt: WritingAttempt) {
        do {
            revisionID = try WritingUseCases.open(attempt.task, revising: attempt.id, in: store)
            issue = nil
        } catch { issue = error.localizedDescription }
    }
}

private struct WritingReviewCard: View {
    let store: StudyStore
    let attempt: WritingAttempt

    @State private var review: WritingSelfReview
    @State private var saved = false
    @State private var issue: String?

    init(store: StudyStore, attempt: WritingAttempt) {
        self.store = store
        self.attempt = attempt
        _review = State(initialValue: store.state.writing.reviews[attempt.id] ?? WritingSelfReview())
    }

    var body: some View {
        MolaCard {
            Text("四维自评").font(.headline)
            Text("按你的原稿逐项核对，然后写下一条具体修改。")
                .font(.subheadline).foregroundStyle(MolaTheme.muted)
            ForEach(WritingCriterion.allCases) { criterion in
                reviewRow(criterion)
            }
            TextField("下一稿优先修改什么？", text: $review.nextChange, axis: .vertical)
                .lineLimit(2...4)
                .padding(9)
                .background(MolaTheme.pale, in: RoundedRectangle(cornerRadius: 10))
            MolaSecondaryButton("保存自评", icon: "checkmark") {
                do {
                    try WritingUseCases.saveReview(review, id: attempt.id, in: store)
                    issue = nil
                    saved = true
                } catch { issue = error.localizedDescription }
            }
            .accessibilityIdentifier("writing.saveReview")
            if saved { Text("自评已保存").font(.footnote).foregroundStyle(MolaTheme.link) }
            LearningInlineIssue(error: issue)
        }
        .onChange(of: review) { _, _ in saved = false }
    }

    private func reviewRow(_ criterion: WritingCriterion) -> some View {
        let level: Binding<WritingReviewLevel> = Binding {
            review.ratings[criterion] ?? .checkAgain
        } set: { review.ratings[criterion] = $0 }
        return VStack(alignment: .leading, spacing: 6) {
            Divider().overlay(MolaTheme.line)
            Text(criterion.title(for: attempt.task)).font(.headline)
            Text(criterion.checklist(for: attempt.task)).font(.footnote).foregroundStyle(MolaTheme.muted)
            if criterion == .response {
                ForEach(attempt.task.checkpoints, id: \.self) { check in
                    Label(check, systemImage: "square").font(.footnote)
                }
            }
            Picker(criterion.title(for: attempt.task), selection: level) {
                ForEach(WritingReviewLevel.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
        }
    }
}
