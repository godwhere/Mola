import SwiftUI

struct VocabularyWordDetail: View {
    let entry: VocabularyEntry
    let usageID: String
    let preferredAccent: VocabularyAccent
    let playingKey: VocabularyAudioKey?
    let loadingKey: VocabularyAudioKey?
    let onUsage: (String) -> Void
    let onSpeak: (VocabularyAccent, VocabularyAudioKind) -> Void
    var reference: VocabularyReferenceSupplement? = nil
    var usageBookmark: ((VocabularyUsage) -> VocabularyBookmarkButton)? = nil
    var onSelectMeaning: ((VocabularyEntry) -> Void)? = nil
    var prioritizesUsage = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if let detail = entry.lexical, let usage = detail.usages.first(where: { $0.id == usageID }) {
            let related = VocabularyCatalog.relatedEntries(to: entry)
            MolaCard(tint: MolaTheme.paper) {
                Text(entry.text)
                    .font(.system(.largeTitle, design: .serif, weight: .bold))
                    .foregroundStyle(MolaTheme.paperInk)
                    .accessibilityAddTraits(.isHeader)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 7) { wordAudioButtons(detail) }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 0) { wordAudioButtons(detail) }
                }
                if onSelectMeaning != nil && entry.referenceKind == .word {
                    VocabularyGlossList(entry: entry)
                } else {
                    Text(detail.partOfSpeech).font(.footnote.weight(.medium)).foregroundStyle(MolaTheme.muted)
                    Text(entry.meaning).font(.headline)
                }
                if let onSelectMeaning, !related.isEmpty {
                    Menu {
                        ForEach([entry] + related) { meaning in
                            let label = [meaning.lexical?.partOfSpeech, meaning.meaning].compactMap { $0 }.joined(separator: " · ")
                            Button {
                                if meaning.id != entry.id { onSelectMeaning(meaning) }
                            } label: {
                                if meaning.id == entry.id { Label(label, systemImage: "checkmark") } else { Text(label) }
                            }
                        }
                    } label: {
                        Label("切换词义", systemImage: "chevron.down")
                            .font(.subheadline).frame(minHeight: 44)
                    }
                    .menuIndicator(.hidden)
                    .accessibilityLabel("切换词义")
                    .accessibilityValue(detail.partOfSpeech + "，" + entry.meaning)
                    .accessibilityIdentifier("foundation.vocabulary.meaning")
                }
            }
            if onSelectMeaning != nil && !prioritizesUsage {
                VocabularyDefinitionsCard(entry: entry).id(entry.id)
            }
            MolaCard {
                if detail.usages.count > 1 {
                    MolaSelectionRow("用法", value: usage.label, selection: Binding(get: { usageID }, set: { onUsage($0) })) {
                        ForEach(detail.usages) { Text($0.label).tag($0.id) }
                    }
                    .accessibilityLabel("选择用法")
                    .accessibilityIdentifier("vocabulary.usage")
                }
                if let usageBookmark {
                    if typeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 2) {
                            exampleHeading
                            usageBookmark(usage)
                        }
                    } else {
                        HStack {
                            exampleHeading
                            Spacer(minLength: 12)
                            usageBookmark(usage)
                        }
                    }
                } else {
                    exampleHeading
                }
                Text(usage.example).font(.headline)
                Text(usage.translation).font(.subheadline).foregroundStyle(MolaTheme.muted)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 7) { exampleAudioButtons }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 0) { exampleAudioButtons }
                }
            }
            if loadingKey?.entryID == entry.id, loadingKey?.usageID == usageID {
                ProgressView("正在载入发音").font(.footnote)
                    .accessibilityIdentifier("vocabulary.audio.loading")
            } else if let playingKey, playingKey.entryID == entry.id, playingKey.usageID == usageID {
                Text("正在播放 · \(playingKey.accent.label)\(playingKey.kind.label)")
                    .font(.footnote).foregroundStyle(MolaTheme.link)
                    .accessibilityIdentifier("vocabulary.audio.playing")
                    .accessibilityValue("\(playingKey.kind.rawValue):\(playingKey.accent.rawValue):\(playingKey.entryID):\(playingKey.usageID)")
            }
            if onSelectMeaning != nil && prioritizesUsage {
                VocabularyDefinitionsCard(entry: entry).id(entry.id)
            }
            definitionSources(detail)
            let examples = reference?.additionalExamples(for: entry) ?? []
            if let first = examples.first {
                MolaCard {
                    Text("更多例句").font(.subheadline.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    additionalExample(first)
                    if examples.count > 1 {
                        DisclosureGroup("展开其余 \(examples.count - 1) 条例句") {
                            VStack(alignment: .leading, spacing: 12) {
                                ForEach(examples.dropFirst()) { example in additionalExample(example) }
                            }
                        }
                    }
                }
            }
            if onSelectMeaning == nil, !related.isEmpty {
                DisclosureGroup("其他词义与读音") {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(related) { other in
                            Text("\(other.lexical?.partOfSpeech ?? "") · \(other.meaning)").font(.subheadline.bold())
                            if other.referenceKind == .word, let otherDetail = other.lexical, let otherUsage = otherDetail.usages.first {
                                ForEach(VocabularyAccent.allCases) { accent in
                                    if let pronunciation = otherDetail.pronunciation(accent: accent, usageID: otherUsage.id) {
                                        Text("\(accent.label) \(pronunciation.displayIPA)").font(.footnote)
                                    }
                                }
                            }
                            Text(other.example).font(.footnote).foregroundStyle(MolaTheme.muted)
                        }
                    }
                }
            }
        }
    }

    private var exampleHeading: some View {
        Text("例句").font(.subheadline.weight(.semibold)).foregroundStyle(MolaTheme.muted)
            .accessibilityAddTraits(.isHeader)
    }

    private var exampleAudioButtons: some View {
        ForEach(exampleAccents) { accent in playbackButton(accent, kind: .example) }
    }

    private func additionalExample(_ example: VocabularyReferenceExample) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(example.text).font(.subheadline)
            if let translation = example.translation {
                Text(translation).font(.footnote).foregroundStyle(MolaTheme.muted)
            }
            Text(example.source.title).font(.caption).foregroundStyle(MolaTheme.muted)
        }
    }

    @ViewBuilder
    private func definitionSources(_ detail: VocabularyLexicalDetail) -> some View {
        let dictionaries = VocabularyReferenceSource.allCases.map { source in
            (source: source, definitions: reference?.definitions(for: entry, source: source) ?? [])
        }.filter { !$0.definitions.isEmpty }
        if !dictionaries.isEmpty || (detail.note != nil && (reference != nil || ImportedLearningCatalog.source(for: entry.id) != nil)) {
            DisclosureGroup("释义补充与来源") {
                VStack(alignment: .leading, spacing: 10) {
                    if let note = detail.note { Text(note).font(.footnote) }
                    ForEach(dictionaries, id: \.source) { source, definitions in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(source.title).font(.caption.weight(.semibold))
                            ForEach(definitions) { definition in
                                let part = definition.partOfSpeech.map { "\($0.abbreviation) " } ?? ""
                                Text(part + definition.text).font(.footnote)
                            }
                        }
                    }
                }
            }
            .accessibilityIdentifier("foundation.vocabulary.sources")
        } else if let note = detail.note {
            Text(note).font(.footnote)
        }
    }

    private func wordAudioButtons(_ detail: VocabularyLexicalDetail) -> some View {
        ForEach(VocabularyAccent.allCases) { accent in
            if let pronunciation = detail.pronunciation(accent: accent, usageID: usageID) {
                playbackButton(accent, kind: .word, ipa: entry.referenceKind == .word ? pronunciation.displayIPA : nil)
            }
        }
    }

    private func playbackButton(_ accent: VocabularyAccent, kind: VocabularyAudioKind, ipa: String? = nil) -> some View {
        let playing = isPlaying(accent, kind: kind)
        let title = ipa.map { "\(accent.label) \($0)" } ?? accent.label
        let id = kind == .word ? "vocabulary.audio" : "vocabulary.example.audio"
        return Button {
            onSpeak(accent, kind)
        } label: {
            Label(title, systemImage: playing ? "stop.fill" : "speaker.wave.2")
                .font(.caption.weight(.medium))
                .foregroundStyle(playing ? MolaTheme.actionText : MolaTheme.paperInk)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(playing ? MolaTheme.actionFill : MolaTheme.lime, in: Capsule())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(playing ? "停止" : "播放")\(accent.label)\(kind.label)\(ipa.map { "，\($0)" } ?? "")")
        .accessibilityIdentifier("\(id).\(accent.rawValue)")
    }

    private var exampleAccents: [VocabularyAccent] {
        [preferredAccent] + VocabularyAccent.allCases.filter { $0 != preferredAccent }
    }

    private func isPlaying(_ accent: VocabularyAccent, kind: VocabularyAudioKind) -> Bool {
        playingKey == VocabularyAudioKey(entryID: entry.id, usageID: usageID, accent: accent, kind: kind)
    }
}

struct VocabularyBookmarkButton: View {
    let saved: Bool
    let title: String
    let identifier: String
    let action: () -> Void

    var body: some View {
        let label = (saved ? "已收藏" : "收藏") + title
        Button(action: action) {
            Label(label, systemImage: saved ? "bookmark.fill" : "bookmark")
                .font(.subheadline.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(MolaTheme.link)
        .accessibilityLabel(label)
        .accessibilityValue(saved ? "已收藏" : "未收藏")
        .accessibilityHint(saved ? "轻点取消收藏" : "保存到收藏页")
        .accessibilityIdentifier(identifier)
    }
}
