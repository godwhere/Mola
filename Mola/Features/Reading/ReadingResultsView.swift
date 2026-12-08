import SwiftUI

struct ReadingActivityDetail: View {
    let store: StudyStore
    let activity: StudyActivity

    var body: some View {
        if let attempt = store.state.reading.attempts.first(where: { $0.id == activity.id }) {
            ReadingResultsView(store: store, attempt: attempt)
        } else {
            MolaScreen(title: "阅读测试结果", section: .reading) {
                ResourceNotice(text: "原作答已不可用。")
            }
        }
    }
}

struct ReadingResultsView: View {
    let store: StudyStore
    let attempt: ReadingAttempt

    private var set: ReadingTestSet { attempt.run.set }

    var body: some View {
        MolaScreen(title: "阅读测试结果", subtitle: "\(set.title) · v\(set.version)", section: .reading) {
            MolaCard(tint: MolaTheme.blue) {
                Label(attempt.completion.title, systemImage: completionIcon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(attempt.completion == .interrupted ? MolaTheme.warning : MolaTheme.brand)
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Text("\(attempt.score) / \(set.questions.count)")
                        .font(.largeTitle.weight(.heavy))
                        .foregroundStyle(MolaTheme.ink)
                    Text("答对").font(.subheadline).foregroundStyle(MolaTheme.muted)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("reading.score")
                Text("\(attempt.run.previouslySeen ? "再次作答" : "首次独立作答") · 用时 \(readingClock(attempt.elapsedSeconds))")
                    .font(.subheadline).foregroundStyle(MolaTheme.muted)
                if attempt.completion == .interrupted {
                    Text("系统时间发生变化，保留中断前的作答。")
                        .font(.footnote).foregroundStyle(MolaTheme.warning)
                }
                if attempt.score < set.questions.count {
                    Text("可在逐题解析中查看错因、收藏题目。")
                        .font(.footnote).foregroundStyle(MolaTheme.muted)
                }
            }

            Text("逐题解析")
                .font(.headline)
                .foregroundStyle(MolaTheme.ink)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(set.questions.enumerated()), id: \.element.id) { index, question in
                let number = question.item.displayNumber(fallback: index + 1)
                NavigationLink {
                    ReadingQuestionAnalysis(store: store, attempt: attempt, question: question, number: number)
                } label: {
                    let answer = attempt.run.draftAnswers[question.id]
                    let correct = question.item.rule.accepts(answer)
                    MolaCard {
                        MolaRow("第 \(number) 题 · \(question.kind.title)",
                                subtitle: question.item.displayPrompt,
                                icon: correct ? "checkmark.circle" : "text.quote",
                                detail: correct ? "正确" : (answer?.hasContent == true ? "错题" : "未答"))
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("reading.analysis.\(question.id)")
            }

            DisclosureGroup("阅读原文") {
                let references = set.referencedParagraphs
                VStack(spacing: 19) {
                    ForEach(set.paragraphs) { paragraph in
                        ReadingParagraphText(paragraph: paragraph,
                                             markers: attempt.run.markers.filter { $0.paragraphID == paragraph.id },
                                             showReference: references.contains(paragraph.id))
                    }
                }
                .padding(.top, 8)
            }
            .font(.subheadline.weight(.semibold))
            .frame(minHeight: 44)
            .tint(MolaTheme.brand)

            NavigationLink {
                ReadingTestDetail(store: store, set: set)
            } label: {
                MolaActionLabel("再测本题组", icon: "arrow.clockwise")
            }
            .buttonStyle(MolaActionStyle(prominent: false))
        }
    }

    private var completionIcon: String {
        switch attempt.completion {
        case .submitted: "checkmark.circle"
        case .timedOut: "timer"
        case .interrupted: "exclamationmark.circle"
        }
    }
}

struct ReadingQuestionAnalysis: View {
    let store: StudyStore
    let attempt: ReadingAttempt
    let question: ReadingQuestion
    let number: Int

    var body: some View {
        let answer = attempt.run.draftAnswers[question.id]
        let correct = question.item.rule.accepts(answer)
        MolaScreen(title: "阅读解析与错因", subtitle: "\(attempt.run.set.title) · 第 \(number) 题", section: .reading) {
            if let context = question.context?.worksheetContext {
                MolaCard { LearningQuestionContextView(context: context) }
            }
            MolaCard(tint: correct ? MolaTheme.pale : MolaTheme.peach) {
                Text(question.item.displayPrompt)
                    .font(.headline).accessibilityAddTraits(.isHeader)
                Label(correct ? "回答正确" : (answer?.hasContent == true ? "本题答错" : "本题未作答"),
                      systemImage: correct ? "checkmark.circle.fill" : "info.circle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(correct ? MolaTheme.brand : MolaTheme.warning)
                Divider().overlay(MolaTheme.line)
                answerLine("提交的答案", value: question.item.displayAnswer(answer))
                answerLine("正确答案", value: question.item.correctAnswerLabel)
                if let first = attempt.run.firstAnswers[question.id], first != answer {
                    answerLine("首次答案", value: question.item.displayAnswer(first))
                }
            }
            ReadingEvidenceCard(set: attempt.run.set, question: question)
            FavoriteButton(store: store, item: StudyExpression(id: UUID(), text: question.item.prompt,
                           note: question.item.correctAnswerLabel, sourceTitle: attempt.run.set.title,
                           sourceActivityID: attempt.id, createdAt: .now,
                           target: .readingQuestion(attemptID: attempt.id, questionID: question.id)), title: "题目")

        }
    }

    private func answerLine(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(MolaTheme.muted)
            Text(value).font(.headline).foregroundStyle(MolaTheme.ink)
        }
    }
}
