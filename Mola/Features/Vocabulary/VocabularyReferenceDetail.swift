import SwiftUI

struct VocabularyReferenceDetail: View {
    let store: StudyStore
    let entries: [VocabularyEntry]
    let preferredAccent: VocabularyAccent
    private let showsStudyPlanAction: Bool
    private let returnToList: (() -> Void)?
    private let usageEntryID: String?

    @Environment(\.managedWorkspace) private var managed
    @State private var index: Int
    @State private var alternateMeaning: VocabularyEntry?
    @State private var audio = VocabularyAudioPlayer()
    @State private var selectedUsage: String?
    @State private var issue: String?

    init(store: StudyStore, entries: [VocabularyEntry], index: Int, preferredAccent: VocabularyAccent, usageID: String? = nil,
         showsStudyPlanAction: Bool = false, returnToList: (() -> Void)? = nil) {
        self.store = store
        self.entries = entries
        self.preferredAccent = preferredAccent
        self.showsStudyPlanAction = showsStudyPlanAction
        self.returnToList = returnToList
        self.usageEntryID = usageID == nil ? nil : entries[index].id
        _index = State(initialValue: index)
        _selectedUsage = State(initialValue: usageID)
    }

    private var entry: VocabularyEntry { alternateMeaning ?? entries[index] }

    var body: some View {
        let entryBookmark = bookmark(.word(entry), title: "词条", identifier: "foundation.vocabulary.favoriteEntry")
        MolaScreen(section: .vocabulary) {
            if showsStudyPlanAction, entry.lexical?.isValid == true {
                studyPlanAction
            }
            if let usageID = selectedUsage ?? entry.lexical?.usages.first?.id {
                VocabularyWordDetail(entry: entry, usageID: usageID, preferredAccent: preferredAccent,
                                     playingKey: audio.playingKey, loadingKey: audio.loadingKey,
                                     onUsage: selectUsage,
                                     onSpeak: { accent, kind in speak(usageID: usageID, accent: accent, kind: kind) },
                                     reference: VocabularyReferenceCatalog.supplement(for: entry),
                                     usageBookmark: { usage in
                                         bookmark(.usage(usage, of: entry), title: "用法", identifier: "foundation.vocabulary.favoriteUsage")
                                     }, onSelectMeaning: selectMeaning, prioritizesUsage: usageEntryID == entry.id)
            } else {
                MolaCard {
                    Text(entry.text).font(.system(.largeTitle, design: .serif, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    VocabularyGlossList(entry: entry)
                    Text(entry.example)
                    Text(entry.translation).foregroundStyle(MolaTheme.muted)
                }
                VocabularyDefinitionsCard(entry: entry)
            }
            LearningInlineIssue(error: issue ?? audio.issue)
            referenceLinks
        }
        .simultaneousGesture(DragGesture(minimumDistance: 20, coordinateSpace: .global).onEnded { drag in
            let horizontal = drag.translation.width
            guard abs(horizontal) >= 60, abs(horizontal) > abs(drag.translation.height) * 1.5 else { return }
            if horizontal > 0, drag.startLocation.x < 24 {
                // Clearing this specific destination is safe if the system has already popped it.
                returnToList?()
            } else {
                moveEntry(by: horizontal < 0 ? 1 : -1)
            }
        })
        .id(entry.id)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 0) { entryBookmark.labelStyle(.iconOnly) }
            }
        }
        .toolbar(.visible, for: .navigationBar)
        .onDisappear { audio.stop() }
    }

    private var studyPlanAction: some View {
        let queued = store.state.vocabulary.studyPlanEntryIDs.contains(entry.id)
        let studied = store.state.vocabulary.memory(entryID: entry.id)?.hasBeenIntroduced == true
        return MolaSecondaryButton(studied ? "已学，按原计划复习" : queued ? "已加入待学单词" : "加入待学单词",
                                   icon: queued ? "checkmark" : "plus") {
            do { try VocabularyUseCases.queue(entryID: entry.id, in: store); issue = nil }
            catch { issue = error.localizedDescription }
        }
        .disabled(queued)
        .accessibilityIdentifier("articles.lookup.queueWord")
    }

    private func bookmark(_ item: StudyExpression, title: String, identifier: String) -> VocabularyBookmarkButton {
        let saved = item.favoriteTarget.map { FavoriteUseCases.contains($0, in: store) } == true
        return VocabularyBookmarkButton(saved: saved, title: title, identifier: identifier) {
            do {
                try FavoriteUseCases.toggle(item, in: store)
                issue = nil
            } catch { issue = error.localizedDescription }
        }
    }

    @ViewBuilder
    private var referenceLinks: some View {
        let forms = VocabularyReferenceCatalog.wordForms(for: entry)
        let bases = VocabularyReferenceCatalog.baseEntries(for: entry)
        if !forms.isEmpty || !bases.isEmpty {
            MolaCard {
                Text("相关词形").font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(forms) { form in
                    NavigationLink {
                        if let usage = form.usageID {
                            VocabularyReferenceDetail(store: store, entries: [entry], index: 0, preferredAccent: preferredAccent, usageID: usage)
                        } else {
                            formDetail(form)
                        }
                    } label: {
                        linkLabel(form.text, tag: form.label, gloss: form.meaning)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("foundation.vocabulary.form.\(form.id)")
                }
                ForEach(bases) { base in
                    NavigationLink {
                        VocabularyReferenceDetail(store: store, entries: [base], index: 0, preferredAccent: preferredAccent)
                    } label: {
                        linkLabel(base.text, tag: "原形", gloss: base.meaning)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        let phrases = VocabularyReferenceCatalog.relatedPhrases(to: entry)
        if !phrases.isEmpty {
            entryLinks("相关词组/短语", entries: phrases)
        }
    }

    private func entryLinks(_ title: String, entries: [VocabularyEntry]) -> some View {
        MolaCard {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, item in
                NavigationLink {
                    VocabularyReferenceDetail(store: store, entries: entries, index: index, preferredAccent: preferredAccent)
                } label: {
                    linkLabel(item.text, tag: nil, gloss: item.meaning)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("foundation.vocabulary.related.\(item.id)")
            }
        }
    }

    private func linkLabel(_ title: String, tag: String?, gloss: String) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(MolaTheme.link)
                if let tag { Text(tag).font(.caption).foregroundStyle(MolaTheme.muted) }
                Text(gloss).font(.footnote).foregroundStyle(MolaTheme.muted)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(MolaTheme.muted)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func formDetail(_ form: VocabularyReferenceForm) -> some View {
        MolaScreen(title: "词形详情", section: .vocabulary) {
            MolaCard {
                Text(form.text).font(.system(.largeTitle, design: .serif, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text(form.label).font(.subheadline).foregroundStyle(MolaTheme.muted)
                Text(form.meaning).font(.headline)
                LabeledContent("原词", value: entry.text).font(.footnote)
                if form.label == "将来表达" {
                    Text("will 后接动词原形。").font(.footnote).foregroundStyle(MolaTheme.muted)
                } else {
                    Text("词形参考 ECDICT。").font(.footnote).foregroundStyle(MolaTheme.muted)
                }
            }
        }
        .toolbar(.visible, for: .navigationBar)
    }

    private func moveEntry(by offset: Int) {
        let destination = index + offset
        guard entries.indices.contains(destination) else { return }
        selectUsage(nil)
        alternateMeaning = nil
        index = destination
    }

    private func selectMeaning(_ selected: VocabularyEntry) {
        selectUsage(nil)
        if let position = entries.firstIndex(where: { $0.id == selected.id }) {
            alternateMeaning = nil
            index = position
        } else {
            alternateMeaning = selected
        }
    }

    private func selectUsage(_ usage: String?) {
        audio.stop()
        issue = nil
        selectedUsage = usage
    }

    private func speak(usageID: String, accent: VocabularyAccent, kind: VocabularyAudioKind) {
        do {
            let request = try VocabularyAudioRequest.make(entry: entry, usageID: usageID, accent: accent, kind: kind)
            try audio.toggle(request, remote: VocabularyRemoteDownloads.current, workspace: managed)
            issue = nil
        } catch {
            audio.stop()
            issue = error.localizedDescription
        }
    }
}
