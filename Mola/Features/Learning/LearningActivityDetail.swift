import SwiftUI

struct LearningActivityDetail: View {
    let store: StudyStore
    let activity: StudyActivity

    var body: some View {
        switch activity.kind {
        case .lesson:
            MolaScreen(title: activity.title, subtitle: activity.detail, section: .profile) {
                LessonRecap(store: store, runID: activity.id)
                let attempts = store.state.learning.attempts.filter { $0.runID == activity.id }
                ForEach(attempts) { attempt in
                    NavigationLink {
                        ListeningAnalysis(store: store, attempt: attempt)
                    } label: {
                        MolaRow(attempt.question.prompt, subtitle: attempt.evidence.label, icon: "headphones")
                    }
                    .buttonStyle(.plain)
                }
            }
        case .listening:
            ListeningResults(store: store, runID: activity.id)
        case .speaking:
            SpeakingActivityDetail(store: store, activity: activity)
        case .grammar:
            GrammarActivityDetail(store: store, activity: activity)
        case .articleReading, .articleAloud:
            ArticleActivityDetail(store: store, activity: activity)
        case .vocabulary, .reading, .writing:
            MolaScreen(title: activity.title, subtitle: activity.detail, section: .profile) {
                Text(activity.date, format: .dateTime.year().month().day())
                    .font(.subheadline).foregroundStyle(MolaTheme.muted)
            }
        case .review:
            MolaScreen(title: activity.title, subtitle: activity.detail, section: .profile) {
                if let entry = store.state.learning.reviewLog.first(where: { $0.id == activity.id }) {
                    MolaCard(tint: MolaTheme.pale) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("回忆结果 · \(entry.quality.label)").font(.headline)
                            Text("下次复习").font(.caption).foregroundStyle(MolaTheme.muted)
                            Text(entry.nextReviewAt, format: .dateTime.month().day().hour().minute())
                                .font(.subheadline)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    detail(entry)
                } else {
                    LearningEmptyCard(title: "复习记录不可用", message: "可在学习记录中查看其他练习。")
                }
            }
        }
    }

    @ViewBuilder
    private func detail(_ entry: LearningReviewLog) -> some View {
        if case let .reading(set, questionID) = entry.card.prompt {
            ReadingReviewEvidence(set: set, questionID: questionID)
        } else {
            compactEvidence(entry)
        }
    }

    private func compactEvidence(_ entry: LearningReviewLog) -> some View {
        MolaCard {
            VStack(alignment: .leading, spacing: 7) {
                switch entry.card.prompt {
                case let .listening(material, question):
                    Text(material.title).font(.caption).foregroundStyle(MolaTheme.muted)
                    if let context = question.context { LearningQuestionContextView(context: context) }
                    Text(question.prompt).font(.headline)
                    Text("你的回忆：\(question.displayAnswer(entry.recalledAnswer))").font(.subheadline)
                    Text(question.explanation).font(.subheadline).foregroundStyle(MolaTheme.muted)
                case let .expression(expression):
                    Text(expression.sourceTitle).font(.caption).foregroundStyle(MolaTheme.muted)
                    Text(expression.text).font(.headline)
                    if !expression.note.isEmpty { Text(expression.note).font(.subheadline).foregroundStyle(MolaTheme.muted) }
                case .reading:
                    EmptyView()
                }
            }
            .foregroundStyle(MolaTheme.primaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
