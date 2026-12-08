import SwiftUI

struct WritingModelEssayCard: View {
    let store: StudyStore
    let task: WritingTask
    let title: String

    @State private var expanded: Bool

    init(store: StudyStore, task: WritingTask, title: String, initiallyExpanded: Bool = false) {
        self.store = store
        self.task = task
        self.title = title
        _expanded = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        if let model = WritingModelEssayCatalog.essay(for: task, in: store.state.writing) {
            MolaCard {
                Button {
                    expanded.toggle()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "text.quote")
                            .foregroundStyle(MolaSection.writing.ink)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(title).font(.headline)
                            Text("\(model.wordCount) 词").font(.caption).foregroundStyle(MolaTheme.muted)
                        }
                        Spacer()
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold)).foregroundStyle(MolaTheme.muted)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(title)，\(model.wordCount) 词")
                .accessibilityValue(expanded ? "已展开" : "已收起")
                .accessibilityIdentifier("writing.modelEssay.toggle")

                if expanded {
                    Divider()
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(Array(model.paragraphs.enumerated()), id: \.offset) { index, paragraph in
                            Text(verbatim: paragraph)
                                .font(.system(.body, design: .serif))
                                .lineSpacing(4)
                                .foregroundStyle(MolaTheme.primaryText)
                                .textSelection(.enabled)
                                .accessibilityIdentifier("writing.modelEssay.paragraph.\(index + 1)")
                        }
                        FavoriteButton(store: store, item: .writingModel(task), title: "范文",
                                       identifier: "writing.modelEssay.favorite")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

struct WritingModelEssayDetail: View {
    let store: StudyStore
    let task: WritingTask

    var body: some View {
        MolaScreen(title: task.title, subtitle: "写作范文 · \(task.taskLabel)", section: .writing) {
            if let draft = store.state.writing.timedDraft(for: task) {
                MolaCard {
                    Text("本题正在作答").font(.headline)
                        .accessibilityIdentifier("writing.modelEssay.locked")
                    Text("交卷后可查看这篇范文。").font(.subheadline).foregroundStyle(MolaTheme.muted)
                }
                NavigationLink {
                    WritingSession(store: store, id: draft.id)
                } label: {
                    MolaActionLabel("回到写作作答", icon: "pencil")
                }
                .buttonStyle(MolaActionStyle(prominent: true))
                .accessibilityIdentifier("writing.modelEssay.resume")
            } else if WritingModelEssayCatalog.essay(for: task) != nil {
                DisclosureGroup("查看题目") {
                    WritingQuestionCard(task: task)
                }
                .font(.headline)
                WritingModelEssayCard(store: store, task: task, title: "参考范文", initiallyExpanded: true)
            } else {
                LearningEmptyCard(title: "这个版本暂无完整范文", message: "仍可在原题查看写作要求。")
                WritingQuestionCard(task: task)
            }
        }
    }
}
