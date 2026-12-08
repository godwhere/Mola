import SwiftUI

struct MolaQuestionHeading: View {
    let number: Int
    let kind: String

    var body: some View {
        HStack(spacing: 9) {
            Text(number, format: .number)
                .font(.subheadline.bold().monospacedDigit())
                .foregroundStyle(MolaTheme.actionText)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .frame(minWidth: 30)
                .background(MolaTheme.actionFill, in: RoundedRectangle(cornerRadius: 8))
            Text(kind)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(MolaTheme.brand)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("第 \(number) 题 · \(kind)")
        .accessibilityAddTraits(.isHeader)
    }
}

// Imported task numbers also appear in diagrams and gaps. Keep them in the
// heading without changing the original question or any saved attempt.
extension LearningQuestion {
    private var numberedPrompt: (number: Int, body: Substring)? {
        guard prompt.hasPrefix("原题 "), let separator = prompt.range(of: " · "),
              let number = Int(prompt[..<separator.lowerBound].dropFirst(3)),
              separator.upperBound != prompt.endIndex else { return nil }
        return (number, prompt[separator.upperBound...])
    }

    func displayNumber(fallback: Int) -> Int { numberedPrompt?.number ?? fallback }
    var displayPrompt: String { numberedPrompt.map { String($0.body) } ?? prompt }
}

extension LearningQuestionContext {
    var worksheetContext: LearningQuestionContext? {
        guard text.hasPrefix("原题 ") else { return self }
        let lines = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        guard lines[0].wholeMatch(of: #/原题 [0-9]+(?:[–-][0-9]+)?/#) != nil else { return self }
        let body = lines.dropFirst().first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return body.isEmpty && imageName == nil ? nil : .init(text: body, imageName: imageName)
    }
}

struct MolaMatchingAnswer: View {
    let question: LearningQuestion
    @Binding var answer: LearningAnswer?

    var body: some View {
        let selection = Binding<String>(
            get: { if case let .choice(id) = answer { id } else { "" } },
            set: { answer = $0.isEmpty ? nil : .choice($0) }
        )
        let selected = question.options.first { answer == .choice($0.id) }
        return MolaSelectionRow("选项", value: selected.map { "\($0.id) · \($0.text)" } ?? "请选择",
                                selection: selection) {
            Text("暂不作答").tag("")
            ForEach(question.options) { option in
                Text("\(option.id) · \(option.text)").tag(option.id)
            }
        }
    }
}
