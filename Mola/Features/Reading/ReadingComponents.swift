import SwiftUI

struct ReadingParagraphText: View {
    let paragraph: ReadingParagraph
    var markers: [ReadingTextSpan] = []
    var showReference = false

    var body: some View {
        Text(highlighted)
            .font(.body)
            .foregroundStyle(MolaTheme.primaryText)
            .lineSpacing(5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }

    private var highlighted: AttributedString {
        var attributed = AttributedString(paragraph.text)
        for marker in markers {
            guard let range = marker.range(in: paragraph),
                  let start = AttributedString.Index(range.lowerBound, within: attributed),
                  let end = AttributedString.Index(range.upperBound, within: attributed) else { continue }
            attributed[start ..< end].backgroundColor = MolaTheme.lime
            attributed[start ..< end].foregroundColor = MolaTheme.brand
        }
        guard showReference else { return attributed }
        var reference = AttributedString(paragraph.id + "   ")
        reference.font = .subheadline.bold()
        reference.foregroundColor = MolaTheme.brand
        return reference + attributed
    }
}

struct ReadingAnswerView: View {
    let question: ReadingQuestion
    @Binding var answer: LearningAnswer?
    var number: Int?
    var previous: ReadingQuestion?
    var active = true
    var onFinishTyping: () -> Void = {}

    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let instruction = question.item.instruction,
               instruction != previous?.item.instruction || question.context != previous?.context {
                Text(instruction).font(.subheadline).foregroundStyle(MolaTheme.muted)
            }
            if question.context != previous?.context, let context = question.context?.worksheetContext {
                LearningQuestionContextView(context: context)
            }
            if let number { MolaQuestionHeading(number: number, kind: question.kind.title) }
            Text(question.item.displayPrompt)
                .font(.body.weight(.semibold))
                .foregroundStyle(MolaTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
            if question.kind.usesTextAnswer {
                TextField("输入英文答案", text: Binding(
                    get: { if case let .text(value) = answer { value } else { "" } },
                    set: { answer = $0.isEmpty ? nil : .text($0) }
                ))
                .font(.body.weight(.medium))
                .padding(14)
                .background(MolaTheme.surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(inputFocused ? MolaTheme.brand : MolaTheme.line))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($inputFocused)
                .submitLabel(.done)
                .onSubmit { inputFocused = false }
                .onChange(of: inputFocused) { _, focused in if !focused { onFinishTyping() } }
                .onChange(of: active) { _, active in if !active { inputFocused = false } }
                .accessibilityLabel(number.map { "第 \($0) 题，输入英文答案" } ?? "输入英文答案")
                .accessibilityIdentifier("reading.answer.\(question.id)")
                if case let .text(_, _, limit) = question.item.rule,
                   case let .text(value) = answer, LearningAnswerRule.wordCount(value) > limit {
                    Text("本题最多 \(limit) 个英文单词。")
                        .font(.footnote).foregroundStyle(MolaTheme.error)
                }
            } else if isJudgment && typeSize < .xxxLarge {
                HStack(spacing: 6) {
                    ForEach(question.item.options) { judgment($0) }
                }
            } else if !isJudgment && question.kind != .singleChoice {
                MolaMatchingAnswer(question: question.item, answer: $answer)
                    .accessibilityIdentifier("reading.answer.\(question.id)")
            } else {
                ForEach(question.item.options) { option in
                    choice(option)
                }
            }
        }
    }

    private var isJudgment: Bool {
        question.kind == .trueFalseNotGiven || question.kind == .yesNoNotGiven
    }

    private func judgment(_ option: LearningQuestion.Option) -> some View {
        let selected = answer == .choice(option.id)
        return Button { answer = .choice(option.id) } label: {
            Text(option.text)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .multilineTextAlignment(.center)
                .foregroundStyle(selected ? MolaTheme.actionText : MolaTheme.ink)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(selected ? MolaTheme.actionFill : MolaTheme.surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(MolaTheme.line, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("reading.answer.\(question.id).\(option.id)")
    }

    private func choice(_ option: LearningQuestion.Option) -> some View {
        let selected = answer == .choice(option.id)
        return Button {
            answer = .choice(option.id)
        } label: {
            HStack(spacing: 12) {
                if question.kind != .trueFalseNotGiven && question.kind != .yesNoNotGiven {
                    Text(choiceLabel(option))
                        .font(.subheadline.weight(.semibold))
                        .frame(minWidth: 22)
                }
                Text(option.text)
                    .fontWeight(selected ? .semibold : .regular)
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? MolaTheme.brand : MolaTheme.muted)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(MolaTheme.ink)
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .frame(minHeight: 47)
            .background(selected ? MolaTheme.pale : MolaTheme.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? MolaTheme.link : MolaTheme.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("reading.answer.\(question.id).\(option.id)")
    }

    private func choiceLabel(_ option: LearningQuestion.Option) -> String {
        guard option.id.hasPrefix("choice-"),
              let index = question.item.options.firstIndex(of: option) else { return option.id }
        return String("ABCDEFGHIJKLMNOPQRSTUVWXYZ".dropFirst(index).prefix(1))
    }
}

struct ReadingReviewQuestion: View {
    let set: ReadingTestSet
    let questionID: String
    @Binding var answer: LearningAnswer?

    var body: some View {
        if let question = set.questions.first(where: { $0.id == questionID }) {
            DisclosureGroup("阅读原文") {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(set.paragraphs) { paragraph in
                        ReadingParagraphText(paragraph: paragraph, showReference: set.referencedParagraphs.contains(paragraph.id))
                    }
                }
                .padding(.top, 12)
            }
            .tint(MolaTheme.link)
            .frame(minHeight: 44)
            ReadingAnswerView(question: question, answer: $answer)
        }
    }
}

struct ReadingReviewEvidence: View {
    let set: ReadingTestSet
    let questionID: String

    var body: some View {
        if let question = set.questions.first(where: { $0.id == questionID }) {
            Text("正确答案 · \(question.item.correctAnswerLabel)")
                .font(.headline)
            ReadingEvidenceCard(set: set, question: question)
        }
    }
}

struct ReadingEvidenceCard: View {
    let set: ReadingTestSet
    let question: ReadingQuestion

    var body: some View {
        MolaCard {
            Label(evidenceTitle, systemImage: "text.quote").font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(question.evidence.excerpt)
                .lineSpacing(4)
                .font(.body)
                .textSelection(.enabled)
            if let paragraph = set.paragraphs.first(where: { $0.id == question.evidence.paragraphID }) {
                DisclosureGroup("查看整段") {
                    ReadingParagraphText(paragraph: paragraph, markers: [question.evidence])
                        .padding(.top, 8)
                }
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
                .tint(MolaTheme.link)
            }
        }
        MolaCard {
            Text("解析").font(.headline).accessibilityAddTraits(.isHeader)
            Text(question.item.explanation)
                .font(.subheadline)
            Divider().overlay(MolaTheme.line)
            Text("改写与定位").font(.headline)
            Text(question.paraphrase)
                .font(.subheadline)
            Divider().overlay(MolaTheme.line)
            Text("常见错因").font(.headline)
            Text(question.item.misconception)
                .font(.subheadline)
        }
    }

    private var evidenceTitle: String {
        question.item.rule.accepts(.choice(ReadingJudgment.notGiven.rawValue)) ? "相关原文" : "原文证据"
    }
}
