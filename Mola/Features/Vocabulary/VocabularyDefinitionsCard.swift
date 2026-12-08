import SwiftUI

struct VocabularyGlossList: View {
    let entry: VocabularyEntry
    var compact = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let glosses = VocabularyDefinitionCatalog.glosses(for: entry)
        VStack(alignment: .leading, spacing: compact ? 3 : 6) {
            ForEach(glosses) { gloss in
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    let label = gloss.id == glosses.first?.id && !compact && entry.referencePart != nil
                        ? entry.lexical?.partOfSpeech ?? gloss.partOfSpeech : gloss.partOfSpeech
                    Text(compact ? gloss.abbreviation : label)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(MolaTheme.muted)
                        .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
                        .accessibilityLabel(label)
                    Text(verbatim: gloss.text)
                        .font(compact ? .subheadline : (gloss.id == glosses.first?.id ? .headline : .body))
                        .foregroundStyle(MolaTheme.paperInk)
                        .lineLimit(compact && !typeSize.isAccessibilitySize ? (glosses.count == 1 ? 3 : 1) : nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("vocabulary.gloss.\(gloss.id)")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct VocabularyDefinitionsCard: View {
    let entry: VocabularyEntry
    @State private var expanded = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let groups = VocabularyDefinitionCatalog.groups(for: entry)
        let total = groups.reduce(0) { $0 + $1.senses.count }
        if total > 0 {
            MolaCard {
                HStack {
                    Text("词典释义").font(.headline).accessibilityAddTraits(.isHeader)
                    Text("\(total) 个义项").font(.caption.monospacedDigit())
                        .foregroundStyle(MolaTheme.muted)
                        .accessibilityIdentifier("vocabulary.definitions.count")
                    Spacer(minLength: 0)
                    Button {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { expanded.toggle() }
                    } label: {
                        HStack(spacing: 4) {
                            Text(expanded ? "收起" : "展开")
                            Image(systemName: "chevron.down")
                                .font(.caption.weight(.semibold))
                                .rotationEffect(.degrees(expanded ? 180 : 0))
                        }
                        .font(.subheadline.weight(.medium))
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(MolaSection.vocabulary.ink)
                    .accessibilityLabel(expanded ? "收起词典释义" : "展开词典释义")
                    .accessibilityValue(expanded ? "已展开" : "已收起")
                    .accessibilityIdentifier("vocabulary.definitions.expand")
                }
                ForEach(Array((expanded ? groups : []).enumerated()), id: \.offset) { index, group in
                    VStack(alignment: .leading, spacing: 7) {
                        Text(group.partOfSpeech)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(MolaSection.vocabulary.ink)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(MolaSection.vocabulary.tint, in: RoundedRectangle(cornerRadius: 5))
                            .accessibilityAddTraits(.isHeader)
                        if let summary = group.chineseSummary {
                            Text(verbatim: summary).font(.subheadline.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        ForEach(Array(group.senses.enumerated()), id: \.element.id) { position, sense in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("\(position + 1).").monospacedDigit().foregroundStyle(MolaTheme.muted)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: sense.text).textSelection(.enabled)
                                        .accessibilityIdentifier("vocabulary.definitions.sense.\(index).\(position)")
                                    if let english = sense.englishGloss {
                                        Text(verbatim: english).font(.footnote).foregroundStyle(MolaTheme.muted)
                                            .textSelection(.enabled)
                                    }
                                }
                            }
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if expanded {
                    let hasChineseSummary = groups.contains { $0.chineseSummary != nil }
                    let sources = groups.flatMap(\.senses).reduce(into: hasChineseSummary ? ["ECDICT"] : []) { names, sense in
                        if !names.contains(sense.source) { names.append(sense.source) }
                    }
                    Text(sources.joined(separator: " · ")).font(.caption).foregroundStyle(MolaTheme.muted)
                }
            }
        }
    }
}
