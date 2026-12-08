import SwiftUI

struct SpeakingModelResponseCard: View {
    enum Placement {
        case task, practice, playback, favorite

        var title: String {
            switch self {
            case .task: "学习参考回答"
            case .practice, .favorite: "参考回答"
            case .playback: "对照参考回答"
            }
        }
    }

    let store: StudyStore
    let cue: SpeakingCue
    let kind: SpeakingTaskKind
    let placement: Placement
    @State private var expanded = false
    @State private var issue: String?

    var body: some View {
        let formal = SpeakingTaskContext(kind: kind, entry: .test)
        if store.state.speaking.hasUnfinishedAnswer(for: cue, context: formal) {
            if placement == .favorite {
                MolaCard {
                    Label("这道题有未提交的正式测试", systemImage: "lock")
                        .font(.headline)
                        .accessibilityIdentifier("speaking.modelResponse.locked")
                    Text("提交本次测试后，即可在这里查看参考回答。")
                        .font(.subheadline).foregroundStyle(MolaTheme.muted)
                }
            }
        } else if let model = SpeakingModelResponseCatalog.response(for: cue) {
            MolaCard {
                Button {
                    if expanded { expanded = false } else { openModel() }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "text.quote").foregroundStyle(MolaSection.speaking.ink)
                        Text(placement.title).font(.headline)
                        Spacer()
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold)).foregroundStyle(MolaTheme.muted)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(placement.title)
                .accessibilityValue(expanded ? "已展开" : "已收起")
                .accessibilityIdentifier("speaking.modelResponse.toggle")
                if expanded {
                    FavoriteButton(store: store, item: .speakingModel(cue, kind: kind),
                                   title: "口语范文", identifier: "speaking.modelResponse.favorite")
                    SpeakingModelResponseContent(model: model, kind: kind)
                }
                LearningInlineIssue(error: issue)
            }
            .onAppear {
                if placement == .favorite { openModel() }
            }
        } else if placement == .favorite {
            MolaCard {
                Label("此版本的参考回答暂不可用", systemImage: "text.book.closed")
                    .font(.headline)
            }
        }
    }

    private func openModel() {
        do {
            if placement != .playback {
                try SpeakingUseCases.recordCueExposure(cue, entry: kind == .short ? .learning : .practice, in: store)
            }
            expanded = true
            issue = nil
        } catch {
            expanded = false
            issue = error.localizedDescription
        }
    }
}

struct SpeakingModelFavoriteDetail: View {
    let store: StudyStore
    let cue: SpeakingCue
    let kind: SpeakingTaskKind

    var body: some View {
        MolaScreen(title: cue.title, subtitle: "口语范文 · " + kind.title, section: .speaking) {
            SpeakingModelResponseCard(store: store, cue: cue, kind: kind, placement: .favorite)
        }
    }
}

struct SpeakingModelResponseContent: View {
    let model: SpeakingModelResponse
    let kind: SpeakingTaskKind

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(model.sections.enumerated()), id: \.element.id) { index, section in
                Divider().overlay(MolaTheme.line)
                VStack(alignment: .leading, spacing: 7) {
                    Text(kind.isQuestionSet ? "\(index + 1). \(section.question)" : section.question)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MolaSection.speaking.ink)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("speaking.modelResponse.question.\(index + 1)")
                    Text(section.answer)
                        .font(.system(.body, design: .serif))
                        .lineSpacing(4)
                        .foregroundStyle(MolaTheme.primaryText)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("speaking.modelResponse.answer.\(index + 1)")
                }
            }
            if model.source.contains("AI 辅助") {
                Text("AI 辅助编写").font(.caption).foregroundStyle(MolaTheme.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
