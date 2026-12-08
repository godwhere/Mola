import SwiftUI

struct VocabularyWordList: View {
    let store: StudyStore

    @State private var filter = Filter()
    @State private var issue: String?
    @State private var route: Route?
    @State private var entryToReveal: String?
    @State private var snapshot: VocabularyListSnapshot?
    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []
    @State private var notice: String?
    @State private var headerScrolledAway = false
    @State private var showHeaderRequest = 0
    @State private var editingSearch = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .subheadline) private var kindWidth: CGFloat = 114

    private struct Filter: Equatable {
        var bookID: String?
        var kind: VocabularyReferenceKind = .word
        var query = ""
        var favoritesOnly = false

        var browsingAlphabetically: Bool { query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private struct Route: Hashable {
        let id = UUID()
        let entries: [VocabularyEntry]
        let index: Int
        let headerWasOffscreen: Bool

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    var body: some View {
        let favorites = VocabularyUseCases.favoriteIDs(in: store)
        Group {
            if let snapshot {
                VocabularyAlphabetList(snapshot: snapshot, filter: filter, favorites: favorites,
                                       accent: store.state.vocabulary.settings.preferredAccent,
                                       isSelecting: isSelecting, selected: $selectedIDs,
                                       onOpen: openEntry,
                                       showHeaderRequest: showHeaderRequest, headerScrolledAway: $headerScrolledAway,
                                       entryToReveal: $entryToReveal) {
                    if !editingSearch { FoundationDirectoryHeading(title: "单词表") }
                    controls(count: snapshot.entries.count)
                        .background(MolaTheme.pale)
                    if let issue { LearningInlineIssue(error: issue).padding(.horizontal, 16) }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isSelecting && !editingSearch { selectionBar }
        }
        .overlay(alignment: .bottom) {
            if let notice {
                Text(notice)
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 8)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("foundation.vocabulary.favoriteNotice")
                    .task(id: notice) {
                        try? await Task.sleep(for: .seconds(4))
                        if !Task.isCancelled { self.notice = nil }
                    }
            }
        }
        .navigationDestination(item: $route) { selection in
            VocabularyReferenceDetail(store: store, entries: selection.entries, index: selection.index,
                                      preferredAccent: store.state.vocabulary.settings.preferredAccent, returnToList: { route = nil })
        }
        .onChange(of: route) { previous, current in
            if current == nil, let previous, previous.headerWasOffscreen {
                entryToReveal = previous.entries[previous.index].id
            }
        }
        .modifier(FoundationDirectoryCover(title: "单词表", image: "FoundationVocabularyCover", editing: editingSearch,
            searchTitle: filter.browsingAlphabetically ? "单词表" : "\((snapshot?.entries.count ?? 0).formatted()) 个词条"))
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(MolaTheme.paper, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if headerScrolledAway && !editingSearch {
                    Button("显示筛选", systemImage: "line.3.horizontal.decrease") { showHeaderRequest += 1 }
                        .accessibilityIdentifier("foundation.vocabulary.showHeader")
                }
                if editingSearch {
                    Button("完成", action: dismissSearch)
                        .accessibilityLabel("结束搜索")
                        .accessibilityIdentifier("foundation.vocabulary.finishSearch")
                } else {
                    Button(isSelecting ? "取消" : "选择") {
                        isSelecting.toggle()
                        selectedIDs.removeAll()
                        notice = nil
                        issue = nil
                    }
                    .accessibilityIdentifier("foundation.vocabulary.select")
                }
            }
        }
        .onChange(of: filter, initial: true) { refresh(favorites: favorites) }
        .onChange(of: favorites) {
            selectedIDs.subtract(favorites)
            if filter.favoritesOnly { refresh(favorites: favorites) }
        }
        .background(MolaTheme.paper.ignoresSafeArea())
    }

    private func refresh(favorites: Set<String>) {
        let entries = VocabularyCatalog.referenceEntries(bookID: filter.bookID, matching: filter.query, kind: filter.kind,
                                                         favoriteIDs: filter.favoritesOnly ? favorites : nil)
        snapshot = VocabularyListSnapshot(entries: entries, alphabetized: filter.browsingAlphabetically)
    }

    private func dismissSearch() {
        if editingSearch {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }

    private func openEntry(_ entry: VocabularyEntry) {
        dismissSearch()
        if isSelecting {
            if !selectedIDs.insert(entry.id).inserted { selectedIDs.remove(entry.id) }
            return
        }
        guard let snapshot, let index = snapshot.indicesByID[entry.id] else { return }
        route = Route(entries: snapshot.entries, index: index, headerWasOffscreen: headerScrolledAway)
    }

    private var selectionBar: some View {
        VStack(spacing: 5) {
            if let snapshot {
                let hidden = selectedIDs.filter { snapshot.indicesByID[$0] == nil }.count
                if hidden > 0 {
                    Text("另含其他筛选下选中的 \(hidden) 个词条")
                        .font(.footnote)
                        .foregroundStyle(MolaTheme.muted)
                }
            }
            Button(action: addSelection) {
                VocabularyActionLabel(title: "收藏所选（\(selectedIDs.count)）", icon: "bookmark")
            }
            .disabled(selectedIDs.isEmpty)
            .accessibilityIdentifier("foundation.vocabulary.addSelection")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
        .background(MolaTheme.paper)
    }

    private func addSelection() {
        do {
            let entries = selectedIDs.compactMap { VocabularyCatalog.entry(id: $0) }
            let added = try FavoriteUseCases.save(entries.map { .word($0) }, in: store)
            selectedIDs.removeAll()
            isSelecting = false
            issue = nil
            notice = added == 0 ? "所选词条均已收藏" : "已收藏 \(added) 个词条"
        } catch {
            issue = error.localizedDescription
        }
    }

    private func controls(count: Int) -> some View {
        VStack(spacing: 3) {
            MolaDirectorySearchBar(prompt: "搜索英文或释义", identifier: "foundation.vocabulary.search",
                                   text: $filter.query, editing: $editingSearch) {
                kindControl
            }

            if !editingSearch {
                HStack(spacing: 8) {
                    bookControl
                    Button {
                        filter.favoritesOnly.toggle()
                    } label: {
                        Label("收藏", systemImage: filter.favoritesOnly ? "bookmark.fill" : "bookmark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(filter.favoritesOnly ? MolaTheme.brand : MolaTheme.ink)
                            .modifier(MolaDirectoryButtonSurface(selected: filter.favoritesOnly))
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityIdentifier("foundation.vocabulary.favorites")
                    .accessibilityLabel("只看收藏")
                    .accessibilityAddTraits(filter.favoritesOnly ? .isSelected : [])
                    Spacer(minLength: 0)
                    if !typeSize.isAccessibilitySize {
                        ViewThatFits(in: .horizontal) {
                            Text("\(count.formatted()) 个词条")
                                .font(.caption).foregroundStyle(MolaTheme.muted).fixedSize()
                            Color.clear.frame(width: 0, height: 0)
                        }
                    }
                }
                .padding(.horizontal, 4)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 5)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: editingSearch)
    }

    @ViewBuilder
    private var kindControl: some View {
        if typeSize.isAccessibilitySize {
            MolaCompactPicker("词条类型", value: filter.kind.title, selection: $filter.kind) { kindOptions }
                .accessibilityIdentifier("foundation.vocabulary.kind")
        } else {
            Picker("词条类型", selection: $filter.kind) { kindOptions }
                .pickerStyle(.segmented)
                .frame(width: kindWidth)
                .accessibilityIdentifier("foundation.vocabulary.kind")
        }
    }

    private var kindOptions: some View {
        ForEach(VocabularyReferenceKind.allCases) { kind in Text(kind.title).tag(kind) }
    }

    private var bookControl: some View {
        let title = VocabularyCatalog.books.first { $0.id == filter.bookID }?.title ?? "全部词书"
        let shortTitle = title.components(separatedBy: " · ").first ?? title
        return MolaCompactPicker("词书", value: shortTitle, selection: $filter.bookID) {
            Text("全部词书").tag(String?.none)
            ForEach(VocabularyCatalog.books) { book in Text(book.title).tag(Optional(book.id)) }
        }
        .accessibilityValue(title)
        .accessibilityIdentifier("foundation.vocabulary.book")
    }

    private struct VocabularyAlphabetList<Header: View>: View {
        let snapshot: VocabularyListSnapshot
        let filter: Filter
        let favorites: Set<String>
        let accent: VocabularyAccent
        let isSelecting: Bool
        @Binding var selected: Set<String>
        let onOpen: (VocabularyEntry) -> Void
        let showHeaderRequest: Int
        @Binding var headerScrolledAway: Bool
        @Binding var entryToReveal: String?
        @ViewBuilder let header: () -> Header

        @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var railVisible = false
        @State private var selectedLetter: String?
        @State private var hideRail: Task<Void, Never>?
        @GestureState private var scrubbing = false

        private let topAnchor = "list-top"
        private let railWidth: CGFloat = 26

        var body: some View {
            ScrollViewReader { proxy in
                trackScroll(ScrollView {
                    VStack(spacing: 0) {
                        VStack(spacing: 0, content: header)
                            .id(topAnchor)
                            .background {
                                GeometryReader { geometry in
                                    Color.clear.preference(key: VocabularyHeaderVisibility.self,
                                        value: geometry.frame(in: .named("vocabulary.directory")).maxY <= 1)
                                }
                            }
                        if snapshot.entries.isEmpty {
                            ContentUnavailableView(filter.favoritesOnly ? "没有匹配的收藏" : "没有匹配的\(filter.kind.title)",
                                                   systemImage: filter.favoritesOnly ? "bookmark" : "magnifyingglass",
                                                   description: Text("试试其他拼写、中文词义或词书。"))
                                .accessibilityIdentifier("foundation.vocabulary.empty")
                        }
                    }
                    LazyVStack(spacing: 0) {
                        ForEach(snapshot.sections) { section in
                            if !section.id.isEmpty {
                                Text(section.id)
                                    .font(.system(.headline, design: .serif, weight: .bold))
                                    .foregroundStyle(MolaTheme.paperInk)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 6)
                                    .background(MolaTheme.lime.opacity(0.45))
                                    .accessibilityAddTraits(.isHeader)
                                    .accessibilityIdentifier("foundation.vocabulary.section.\(section.id)")
                                    .id(section.id)
                            }
                            ForEach(section.rows) { row in
                                let entry = snapshot.entries[row.index]
                                VStack(spacing: 0) {
                                    VocabularyTableRow(entry: entry, accent: accent, starred: favorites.contains(entry.id),
                                                       isSelecting: isSelecting, selected: $selected,
                                                       onOpen: { onOpen(entry) })
                                    Divider()
                                }
                                .id(entry.id)
                            }
                        }
                    }
                    .padding(.leading, 16)
                    .padding(.trailing, filter.browsingAlphabetically ? railWidth + 4 : 16)
                    .padding(.bottom, 16)
                })
                .coordinateSpace(name: "vocabulary.directory")
                .onPreferenceChange(VocabularyHeaderVisibility.self) { value in
                    if #unavailable(iOS 18.0) { headerScrolledAway = value }
                }
                .onChange(of: showHeaderRequest) { proxy.scrollTo(topAnchor, anchor: .top) }
                .task(id: entryToReveal) {
                    guard let entryToReveal else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    proxy.scrollTo(entryToReveal)
                    self.entryToReveal = nil
                }
                .scrollDismissesKeyboard(.interactively)
                .scrollIndicators(filter.browsingAlphabetically ? .hidden : .automatic)
                .accessibilityIdentifier("foundation.vocabulary.rows")
                .overlay(alignment: .trailing) {
                    if filter.browsingAlphabetically && !snapshot.entries.isEmpty {
                        ZStack {
                            if railVisible || voiceOver {
                                alphabetRail(proxy).padding(.trailing, 2)
                                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: 6)))
                            }
                        }
                        .animation(.easeOut(duration: reduceMotion ? 0.12 : (railVisible ? 0.16 : 0.22)), value: railVisible)
                    }
                }
                .onChange(of: scrubbing) { _, active in
                    if !active { dismissRailAfterDelay() }
                }
                .onChange(of: filter) {
                    clearRail()
                    proxy.scrollTo(topAnchor, anchor: .top)
                }
                .onDisappear(perform: clearRail)
            }
        }

        @ViewBuilder
        private func trackScroll<Content: View>(_ scroll: Content) -> some View {
            let tracked = scroll.simultaneousGesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { drag in
                        if abs(drag.translation.height) > abs(drag.translation.width) { showRail() }
                    }
                    .onEnded { _ in dismissRailAfterDelay() }
            )
            if #available(iOS 18.0, *) {
                tracked.onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentOffset.y + geometry.contentInsets.top > 110
                } action: { _, scrolled in
                    headerScrolledAway = scrolled
                }
                .onScrollPhaseChange { _, phase in
                    if phase == .interacting || phase == .decelerating {
                        showRail()
                    } else if phase == .idle {
                        dismissRailAfterDelay()
                    }
                }
            } else {
                tracked
            }
        }

        private func alphabetRail(_ proxy: ScrollViewProxy) -> some View {
            let letters = snapshot.indexLetters
            return GeometryReader { geometry in
                let rowHeight = max((geometry.size.height - 8) / CGFloat(letters.count), 1)
                VStack(spacing: 0) {
                    ForEach(letters, id: \.self) { letter in
                        let enabled = snapshot.sectionIDs.contains(letter)
                        Button {
                            jump(to: letter, proxy: proxy)
                            dismissRailAfterDelay()
                        } label: {
                            Text(letter)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(enabled ? MolaTheme.link : MolaTheme.muted.opacity(0.45))
                                .frame(maxWidth: .infinity)
                                .frame(height: rowHeight)
                                .background(selectedLetter == letter ? MolaTheme.lime : .clear, in: Capsule())
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!enabled)
                        .accessibilityLabel("跳到 \(letter)")
                        .accessibilityIdentifier("foundation.vocabulary.alphabet.\(letter)")
                    }
                }
                .padding(.vertical, 4)
                .background(.regularMaterial, in: Capsule())
                .contentShape(Rectangle())
                .highPriorityGesture(DragGesture(minimumDistance: 0)
                    .updating($scrubbing) { _, active, _ in active = true }
                    .onChanged { value in
                        hideRail?.cancel()
                        let index = min(max(Int((value.location.y - 4) / rowHeight), 0), letters.count - 1)
                        jump(to: letters[index], proxy: proxy)
                    }
                    .onEnded { _ in dismissRailAfterDelay() })
            }
            .frame(width: railWidth)
            .frame(maxHeight: CGFloat(letters.count * 16 + 8))
            .padding(.vertical, 8)
        }

        private func jump(to letter: String, proxy: ScrollViewProxy) {
            guard snapshot.sectionIDs.contains(letter), letter != selectedLetter else { return }
            selectedLetter = letter
            proxy.scrollTo(letter, anchor: .top)
        }

        private func showRail() {
            guard filter.browsingAlphabetically else { return }
            hideRail?.cancel()
            if !scrubbing { selectedLetter = nil }
            railVisible = true
        }

        private func dismissRailAfterDelay() {
            guard railVisible, !scrubbing else { return }
            hideRail?.cancel()
            hideRail = Task { @MainActor in
                do {
                    try await Task.sleep(for: .seconds(3))
                    guard !Task.isCancelled, !scrubbing else { return }
                    railVisible = false
                    selectedLetter = nil
                } catch { return }
            }
        }

        private func clearRail() {
            hideRail?.cancel()
            hideRail = nil
            railVisible = false
            selectedLetter = nil
        }
    }
}

private struct VocabularyHeaderVisibility: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = nextValue() }
}

private struct VocabularyListSnapshot {
    struct Row: Identifiable {
        let id: String
        let index: Int
    }

    struct Section: Identifiable {
        let id: String
        let rows: [Row]
    }

    private static let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init)
    let entries: [VocabularyEntry]
    let indicesByID: [String: Int]
    let sections: [Section]
    let sectionIDs: Set<String>
    var indexLetters: [String] { sectionIDs.contains("#") ? Self.alphabet + ["#"] : Self.alphabet }

    init(entries: [VocabularyEntry], alphabetized: Bool) {
        let grouped = alphabetized ? Dictionary(grouping: entries, by: \.referenceInitial) : ["": entries]
        let keys = alphabetized ? Self.alphabet + ["#"] : [""]
        var orderedEntries: [VocabularyEntry] = []
        var sections: [Section] = []
        for key in keys {
            guard let group = grouped[key] else { continue }
            let start = orderedEntries.count
            let rows = group.enumerated().map { Row(id: $0.element.id, index: start + $0.offset) }
            orderedEntries.append(contentsOf: group)
            sections.append(Section(id: key, rows: rows))
        }
        self.entries = orderedEntries
        indicesByID = Dictionary(uniqueKeysWithValues: orderedEntries.indices.map { (orderedEntries[$0].id, $0) })
        self.sections = sections
        sectionIDs = Set(sections.map(\.id))
    }
}

private struct VocabularyTableRow: View {
    let entry: VocabularyEntry
    let accent: VocabularyAccent
    let starred: Bool
    let isSelecting: Bool
    @Binding var selected: Set<String>
    let onOpen: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    private var isSelected: Bool { selected.contains(entry.id) }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                if isSelecting {
                    Image(systemName: isSelected || starred ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? MolaTheme.brand : MolaTheme.muted)
                        .accessibilityHidden(true)
                }
                if typeSize.isAccessibilitySize || entry.referenceKind == .phrase {
                    VStack(alignment: .leading, spacing: 3) {
                        headword
                        gloss
                    }
                } else {
                    HStack(spacing: 13) {
                        headword
                        gloss
                    }
                }
            }
            .frame(minHeight: isSelecting ? 48 : 58)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
        .disabled(isSelecting && starred)
        .accessibilityAddTraits(isSelecting && isSelected ? .isSelected : [])
        .accessibilityIdentifier("foundation.vocabulary.word.\(entry.id)")
    }

    private var headword: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(entry.text)
                .font(.system(.title3, design: .serif, weight: .semibold))
                .foregroundStyle(MolaTheme.paperInk)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                .minimumScaleFactor(typeSize.isAccessibilitySize ? 1 : 0.5)
            if isSelecting && starred {
                Text("已收藏").font(.caption).foregroundStyle(MolaTheme.muted)
            } else if !isSelecting, entry.referenceKind == .word, let ipa = entry.referenceIPA(preferredAccent: accent) {
                Text(ipa).font(.caption).foregroundStyle(MolaTheme.muted)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var gloss: some View {
        if entry.referenceKind == .phrase {
            Text(entry.meaning)
                .font(.subheadline)
                .foregroundStyle(MolaTheme.muted)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
        } else {
            VocabularyGlossList(entry: entry, compact: true)
        }
    }
}

struct VocabularyActionLabel: View {
    let title: String
    let icon: String
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Label(title, systemImage: icon)
            .font(.body.weight(.semibold))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 46)
            .foregroundStyle(isEnabled ? MolaTheme.paper : MolaTheme.muted)
            .background(isEnabled ? MolaTheme.paperInk : MolaTheme.pale, in: RoundedRectangle(cornerRadius: 12))
    }
}
