import SwiftUI

struct LearningTag: View {
    let title: String
    var tint = MolaTheme.lime

    init(_ title: String, tint: Color = MolaTheme.lime) {
        self.title = title
        self.tint = tint
    }

    var body: some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(MolaTheme.ink)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(tint, in: Capsule())
    }
}

struct LearningMetric: View {
    let value: String
    let title: String
    var tint = MolaTheme.pale

    var body: some View {
        VStack(spacing: 4) {
            Text(value).font(.headline).foregroundStyle(MolaTheme.primaryText)
            Text(title).font(.caption).foregroundStyle(MolaTheme.muted)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: 59)
        .padding(6)
        .background(tint, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(MolaTheme.line, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

struct LearningAnswerEntry: View {
    let question: LearningQuestion
    let number: Int
    let previous: LearningQuestion?
    @Binding var selection: LearningAnswer?
    @FocusState private var textIsFocused: Bool
    var enabled = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let instruction = question.instruction, !instruction.isEmpty, previous?.instruction != instruction {
                Text(instruction).font(.subheadline).foregroundStyle(MolaTheme.muted)
            }
            if let context = question.context?.worksheetContext, previous?.context?.worksheetContext != context {
                LearningQuestionContextView(context: context)
            }
            MolaQuestionHeading(number: question.displayNumber(fallback: number), kind: kind)
            if !question.displayPrompt.isEmpty {
                Text(question.displayPrompt)
                    .font(.headline)
                    .foregroundStyle(MolaTheme.primaryText)
            }
            switch question.rule {
            case .text(_, _, let maximumWords):
                TextField("填写你听到的内容", text: Binding {
                    if case let .text(value) = selection { return value }
                    return ""
                } set: { selection = .text($0) })
                .font(.body.weight(.medium))
                .padding(14)
                .background(MolaTheme.surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(textIsFocused ? MolaTheme.brand : MolaTheme.line))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($textIsFocused)
                .submitLabel(.done)
                .onSubmit { textIsFocused = false }
                .accessibilityLabel("第 \(question.displayNumber(fallback: number)) 题，填写你听到的内容")
                .accessibilityIdentifier("answer.\(question.id).text")
                if case let .text(value) = selection, LearningAnswerRule.wordCount(value) > maximumWords {
                    Text("这题最多 \(maximumWords) 个词。")
                        .font(.footnote).foregroundStyle(MolaTheme.error)
                }
            case .choice where isMatching:
                MolaMatchingAnswer(question: question, answer: $selection)
                    .accessibilityIdentifier("answer.\(question.id).match")
            case .choice, .multiple:
                ForEach(question.options.indices, id: \.self) { index in
                    let option = question.options[index]
                    let isSelected = selected(option.id)
                    Button {
                        switch question.rule {
                        case .multiple:
                            var current: [String] = []
                            if case let .multiple(ids) = selection { current = ids }
                            if let at = current.firstIndex(of: option.id) {
                                current.remove(at: at)
                            } else {
                                current.append(option.id)
                            }
                            selection = .multiple(current)
                        case .choice, .text:
                            selection = .choice(option.id)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Text(optionMarker(option, at: index))
                                .foregroundStyle(MolaTheme.muted)
                            Text(option.text)
                                .fontWeight(isSelected ? .semibold : .regular)
                                .foregroundStyle(MolaTheme.primaryText)
                            Spacer(minLength: 3)
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isSelected ? MolaTheme.brand : MolaTheme.muted)
                                .accessibilityHidden(true)
                        }
                        .frame(minHeight: 44)
                        .padding(.vertical, 3)
                        .padding(.horizontal, 13)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(isSelected ? MolaTheme.pale : MolaTheme.surface, in: RoundedRectangle(cornerRadius: 11))
                        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(isSelected ? MolaTheme.brand.opacity(0.5) : MolaTheme.line, lineWidth: 1))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("answer.\(question.id).\(option.id)")
                }
            }
        }
        .disabled(!enabled)
    }

    private var isMatching: Bool {
        question.instruction?.hasPrefix("匹配题") == true || question.instruction?.hasPrefix("图示位置匹配") == true
    }

    private var kind: String {
        switch question.rule {
        case .text: "填空"
        case .choice: isMatching ? "匹配" : "单选"
        case .multiple: "多选"
        }
    }

    private func selected(_ id: String) -> Bool {
        switch selection {
        case let .choice(value): value == id
        case let .multiple(values): values.contains(id)
        default: false
        }
    }

    private func optionMarker(_ option: LearningQuestion.Option, at index: Int) -> String {
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        if option.id.count == 1, let letter = option.id.first, letters.contains(letter) { return option.id }
        return letters.indices.contains(index) ? String(letters[index]) : String(index + 1)
    }
}

struct LearningInlineIssue: View {
    let error: String?

    var body: some View {
        if let error {
            Label(error, systemImage: "exclamationmark.circle")
                .font(.footnote)
                .foregroundStyle(MolaTheme.error)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct LearningEmptyCard: View {
    let title: String
    let message: String
    var icon = "leaf"

    var body: some View {
        MolaCard {
            VStack(alignment: .leading, spacing: 8) {
                Label(title, systemImage: icon)
                    .font(.headline)
                    .foregroundStyle(MolaTheme.primaryText)
                Text(message).font(.subheadline).foregroundStyle(MolaTheme.muted)
            }
        }
    }
}
