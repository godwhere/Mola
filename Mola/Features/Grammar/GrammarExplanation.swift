import SwiftUI

struct GrammarExplanation: View {
    let lesson: GrammarLesson
    let compact: Bool
    @State private var expanded: Bool

    init(lesson: GrammarLesson, compact: Bool, initiallyExpanded: Bool = false) {
        self.lesson = lesson
        self.compact = compact
        _expanded = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let featured = GrammarCatalog.featuredExample(for: lesson) {
                Text("对比例句").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                examplePair(featured)
                Divider()
                DisclosureGroup(isExpanded: $expanded) {
                    details(after: featured)
                } label: {
                    Text(compact ? "规则与易错点" : "完整规则与例句")
                        .font(.headline)
                        .frame(minHeight: 44)
                }
                .tint(MolaTheme.paperInk)
                .accessibilityIdentifier("grammar.lesson.details")
            }
        }
        .foregroundStyle(MolaTheme.paperInk)
    }

    private func details(after featured: GrammarExamplePair) -> some View {
        let originals = lesson.examples
        let featuredIsFirst = originals.first?.first == featured.first && originals.first?.second == featured.second
        return VStack(alignment: .leading, spacing: 16) {
            Text("什么时候用").font(.headline).accessibilityAddTraits(.isHeader)
            Text(lesson.useWhen)
            Text("规则").font(.headline).accessibilityAddTraits(.isHeader)
            Text(lesson.rule)
            if !compact {
                ForEach(Array(originals.dropFirst(featuredIsFirst ? 1 : 0).enumerated()), id: \.offset) { _, pair in
                    Divider()
                    examplePair(pair)
                }
            }
            Text("容易混淆的地方").font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(Array(lesson.commonMistakes.prefix(compact ? 1 : lesson.commonMistakes.count).enumerated()), id: \.offset) { _, mistake in
                Text(mistake)
            }
            Text("\(lesson.source) · 内容版本 \(lesson.version)").font(.footnote).foregroundStyle(MolaTheme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }

    private func examplePair(_ pair: GrammarExamplePair) -> some View {
        MolaCard(tint: MolaTheme.surface) {
            sentence(pair.first, translation: pair.firstTranslation, focus: pair.firstFocus)
            Divider()
            sentence(pair.second, translation: pair.secondTranslation, focus: pair.secondFocus)
            Text(pair.explanation)
                .font(.body)
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1).fill(MolaTheme.adaptive(0x96669A, 0xCC9FCE)).frame(width: 3)
                }
        }
    }

    private func sentence(_ english: String, translation: String, focus: GrammarExampleFocus?) -> some View {
        var text = AttributedString(english)
        if let focus {
            if let anchor = focus.anchor, let range = phraseRange(anchor, in: english, attributed: text) {
                text[range].underlineStyle = .single
            }
            if let range = phraseRange(focus.form, in: english, attributed: text) {
                text[range].backgroundColor = MolaTheme.lavender
            }
        }
        return VStack(alignment: .leading, spacing: 4) {
            Text(text).font(.system(.title2, design: .serif, weight: .semibold))
            Text(translation).font(.body).foregroundStyle(MolaTheme.muted)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func phraseRange(_ phrase: String, in sentence: String,
                             attributed: AttributedString) -> Range<AttributedString.Index>? {
        let bounded = "(?<![A-Za-z0-9'’])" + NSRegularExpression.escapedPattern(for: phrase) + "(?![A-Za-z0-9'’])"
        guard let range = sentence.range(of: bounded, options: .regularExpression) else { return nil }
        return Range(range, in: attributed)
    }
}
