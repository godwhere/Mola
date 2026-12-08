import SwiftUI

extension ArticleContent {
    var readingNote: String? {
        guard sourceName.hasPrefix("雅思魔啦") else { return sourceName }
        // Two original articles include a fictional-scenario notice after the credit.
        return sourceName.split(separator: "；", maxSplits: 1).dropFirst().first.map(String.init)
    }
}

struct ArticleFilters {
    var difficulty: ArticleDifficulty?
    var topic: ArticleTopic?
    var length: ArticleLength?
    func matches(_ article: ArticleContent) -> Bool {
        (difficulty == nil || difficulty == article.difficulty)
            && (topic == nil || topic == article.topic)
            && (length?.matches(article.wordCount) ?? true)
    }
}

struct ArticleHome: View {
    let store: StudyStore
    @State private var filters = ArticleFilters()
    @State private var search = ""
    @State private var editingSearch = false
    @State private var showsFilters = false
    @State private var openedArticleID: ArticleContent.ID?

    private var secondaryCount: Int { (filters.topic == nil ? 0 : 1) + (filters.length == nil ? 0 : 1) }

    private var filtered: [ArticleContent] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return ArticleCatalog.articles.filter { article in
            guard filters.matches(article) else { return false }
            if term.isEmpty || article.title.localizedCaseInsensitiveContains(term) || article.topic.title.localizedCaseInsensitiveContains(term) { return true }
            return article.paragraphs.contains {
                $0.text.localizedCaseInsensitiveContains(term) || $0.translation.localizedCaseInsensitiveContains(term)
            }
        }
    }

    var body: some View {
        MolaListScreen(title: "文章", section: .articles, hidesHeading: true) {
            if !editingSearch { Section { FoundationDirectoryHeading(title: "文章") } }
            if !editingSearch, let pending = store.state.articles.pendingRecording {
                Section("未保存的录音") {
                    NavigationLink {
                        ArticleDetail(store: store, article: pending.article, initialMode: .aloud, initialParagraphID: pending.paragraphID)
                    } label: {
                        MolaRow("打开朗读草稿", subtitle: pending.article.title, icon: "waveform", showsChevron: false, section: .articles)
                    }
                }
            }
            Section { filterCard }
            Section {
                if filtered.isEmpty {
                    Text("没有符合条件的文章").foregroundStyle(MolaTheme.muted)
                    Button("清除搜索和筛选") {
                        search = ""
                        filters = ArticleFilters()
                    }
                }
                ForEach(filtered) { article in
                    Button {
                        MolaDirectorySearchField.finishEditing($editingSearch)
                        openedArticleID = article.id
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(article.title)
                                    .font(.system(.headline, design: .serif))
                                    .foregroundStyle(MolaTheme.paperInk)
                                Text("\(article.difficulty.rawValue) · \(article.topic.title) · \(article.wordCount) 词")
                                    .font(.subheadline).foregroundStyle(MolaTheme.muted)
                                Text("阅读约 \(article.readingMinutes) 分钟 · 朗读约 \(article.aloudMinutes) 分钟")
                                    .font(.caption).foregroundStyle(MolaTheme.muted)
                                Text(status(article)).font(.caption).foregroundStyle(MolaTheme.brand)
                            }
                            Spacer(minLength: 6)
                            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                                .foregroundStyle(MolaTheme.muted).accessibilityHidden(true)
                        }.contentShape(Rectangle())
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("articles.item.\(article.id)")
                }
            } header: {
                if !editingSearch { Text("\(filtered.count) 篇文章") }
            }
        }
        .modifier(FoundationDirectoryCover(title: "文章", image: "FoundationArticleCover", editing: editingSearch))
        .onDisappear { MolaDirectorySearchField.finishEditing($editingSearch) }
        .modifier(MolaDirectorySearchNavigation(editing: editingSearch,
            title: search.isEmpty ? "搜索文章" : "\(filtered.count) 篇文章", identifier: "articles.finishSearch") {
            MolaDirectorySearchField.finishEditing($editingSearch)
        })
        .navigationDestination(item: $openedArticleID) { id in
            if let article = ArticleCatalog.articles.first(where: { $0.id == id }) {
                ArticleDetail(store: store, article: article)
            }
        }
        .sheet(isPresented: $showsFilters) {
            MolaDirectoryFilterSheet(title: "筛选文章", resultTitle: "查看 \(filtered.count) 篇文章", section: .articles,
                                     active: secondaryCount > 0, clear: {
                filters.topic = nil
                filters.length = nil
            }, clearIdentifier: "articles.filters.clear", compactDetent: .height(400)) {
                ArticleFilterChoices(filters: $filters)
            }
        }
    }

    private var filterCard: some View {
        MolaDirectorySearchBar(prompt: "搜索文章", identifier: "articles.search",
                               text: $search, editing: $editingSearch) {
            MolaCompactPicker("难度", value: filters.difficulty?.rawValue ?? "难度", selection: $filters.difficulty) {
                Text("全部难度").tag(ArticleDifficulty?.none)
                ForEach(ArticleDifficulty.allCases) { Text($0.rawValue).tag(Optional($0)) }
            }
            .accessibilityValue(filters.difficulty?.rawValue ?? "全部难度")
            .accessibilityIdentifier("articles.filter.difficulty")
            MolaDirectoryFilterButton(active: secondaryCount) { showsFilters = true }
                .accessibilityIdentifier("articles.filters")
        }
    }

    private func status(_ article: ArticleContent) -> String {
        let reading = store.state.articles.progress(for: article)
        let read = reading.map { $0.completedAt == nil ? "读到第 \($0.paragraphIndex + 1) 段" : "阅读已完成" } ?? "尚未阅读"
        return "\(read) · \(store.state.articles.hasCompletedAloud(article) ? "全文朗读已完成" : "朗读待完成")"
    }
}

private struct ArticleFilterChoices: View {
    @Binding var filters: ArticleFilters
    @Environment(\.dynamicTypeSize) private var typeSize

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 8),
              count: typeSize.isAccessibilitySize ? 1 : typeSize >= .xxLarge ? 2 : 3)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("主题").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(ArticleTopic.allCases) { topic in
                    option(topic.title, selected: topic == filters.topic) {
                        filters.topic = topic == filters.topic ? nil : topic
                    }
                    .accessibilityIdentifier("articles.filter.topic.\(topic.rawValue)")
                }
            }
            Text("篇幅").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader).padding(.top, 10)
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(ArticleLength.allCases) { length in
                    option(length.name, detail: length.wordCountLabel, selected: length == filters.length) {
                        filters.length = length == filters.length ? nil : length
                    }
                    .accessibilityIdentifier("articles.filter.length.\(length.rawValue)")
                }
            }
        }
        .foregroundStyle(MolaTheme.ink)
    }

    private func option(_ title: String, detail: String? = nil, selected: Bool, action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Button(action: action) {
            VStack(spacing: 3) {
                HStack(spacing: 5) {
                    if selected { Image(systemName: "checkmark").font(.caption.bold()).accessibilityHidden(true) }
                    Text(title).font(.subheadline.weight(.medium))
                }
                if let detail { Text(detail).font(.caption).foregroundStyle(selected ? MolaTheme.paper : MolaTheme.muted) }
            }
            .foregroundStyle(selected ? MolaTheme.paper : MolaTheme.ink)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(selected ? MolaTheme.brand : MolaTheme.surface, in: shape)
            .overlay { shape.strokeBorder(selected ? MolaTheme.brand : MolaTheme.line) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(selected ? "轻点取消选择" : "轻点选择")
    }
}

enum ArticleLearningMode: String, CaseIterable, Identifiable {
    case reading, intensive, aloud
    var id: Self { self }
    var title: String {
        switch self {
        case .reading: "全文阅读"
        case .intensive: "分段精读"
        case .aloud: "朗读"
        }
    }
}

struct ArticleDetail: View {
    let store: StudyStore
    let article: ArticleContent
    let initialParagraphID: String?
    let rereadID: UUID?
    @State private var mode: ArticleLearningMode
    @AppStorage("mola.article.reader.textSize") private var textSize = ArticleReaderSize.standard
    @State private var error: String?
    @Environment(\.scenePhase) private var scene

    init(store: StudyStore, article: ArticleContent, initialMode: ArticleLearningMode = .reading,
         initialParagraphID: String? = nil, rereadID: UUID? = nil) {
        self.store = store
        self.article = article
        self.initialParagraphID = initialParagraphID
        self.rereadID = rereadID
        _mode = State(initialValue: initialMode)
    }

    var body: some View {
        let saved = FavoriteUseCases.contains(.article(id: article.id, version: article.version), in: store)
        VStack(spacing: 0) {
            modeControl
            if mode == .reading {
                ArticleContinuousReader(store: store, article: article, textSize: textSize, rereadID: rereadID)
            } else {
                MolaScreen(title: article.title, subtitle: "\(article.difficulty.rawValue) · \(article.topic.title) · \(article.wordCount) 词", section: .articles) {
                    if mode == .intensive {
                        ArticleReadingPane(store: store, article: article, rereadID: rereadID)
                    } else {
                        ArticleAloudPane(store: store, article: article, initialParagraphID: initialParagraphID)
                    }
                    if let note = article.readingNote {
                        Text(note).font(.caption).foregroundStyle(MolaTheme.muted)
                    }
                }
            }
            if let error { ResourceNotice(text: error, isError: true) }
        }
        .environment(\.molaSection, .articles)
        .molaPageBackground()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if mode == .reading {
                ToolbarItem(placement: .principal) {
                    let index = store.state.articles.progress(for: article, rereadID: rereadID)?.paragraphIndex ?? 0
                    Text("第 \(index + 1) / \(article.paragraphs.count) 段")
                        .font(.caption.monospacedDigit()).foregroundStyle(MolaTheme.muted)
                        .accessibilityIdentifier("articles.reader.position")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        ForEach(ArticleReaderSize.allCases) { size in
                            Button {
                                textSize = size
                            } label: {
                                if textSize == size { Label(size.title, systemImage: "checkmark") }
                                else { Text(size.title) }
                            }
                            .accessibilityIdentifier("articles.reader.size." + size.rawValue)
                        }
                    } label: {
                        Label("阅读字号", systemImage: "textformat.size")
                    }
                    .accessibilityLabel("阅读字号，" + textSize.title)
                    .accessibilityIdentifier("articles.reader.font")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(saved ? "取消收藏文章" : "收藏文章", systemImage: saved ? "bookmark.fill" : "bookmark") {
                    do { try FavoriteUseCases.toggle(.article(article), in: store); error = nil }
                    catch { self.error = error.localizedDescription }
                }
                .accessibilityLabel(saved ? "取消收藏文章" : "收藏文章")
                .accessibilityValue(saved ? "已收藏" : "未收藏")
                .accessibilityIdentifier("articles.favorite")
            }
        }
        .toolbar(.visible, for: .navigationBar)
        .toolbar(mode == .reading ? .hidden : .automatic, for: .tabBar)
        .task {
            do {
                _ = try ArticleUseCases.open(article, rereadID: rereadID, in: store)
            } catch { self.error = error.localizedDescription }
        }
        .onChange(of: mode) { _, _ in ArticleNarrationPlayer.shared.stop() }
        .onChange(of: scene) { _, phase in if phase != .active { ArticleNarrationPlayer.shared.stop() } }
        .onChange(of: store.replacementCount) { _, _ in ArticleNarrationPlayer.shared.stop() }
        .onDisappear { ArticleNarrationPlayer.shared.stop() }
    }

    private var modeControl: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 3) {
                ForEach(ArticleLearningMode.allCases) { option in
                    Button {
                        mode = option
                    } label: {
                        Text(option.title)
                            .font(.subheadline.weight(option == mode ? .semibold : .regular))
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 5)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundStyle(option == mode ? MolaTheme.paperInk : MolaTheme.muted)
                            .background(option == mode ? MolaTheme.surface : .clear, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .accessibilityAddTraits(option == mode ? .isSelected : [])
                    .accessibilityIdentifier("articles.mode." + option.rawValue)
                }
            }
            .padding(3)
            .background(MolaTheme.pale, in: Capsule())
            MolaSelectionRow("阅读方式", value: mode.title, selection: $mode) {
                ForEach(ArticleLearningMode.allCases) { option in
                    Text(option.title).tag(option)
                        .accessibilityIdentifier("articles.mode." + option.rawValue)
                }
            }
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 570)
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
    }
}

private struct ArticleReadingPane: View {
    let store: StudyStore
    let article: ArticleContent
    let rereadID: UUID?
    @State private var notice: String?
    @State private var error: String?
    private var progress: ArticleProgress? { store.state.articles.progress(for: article, rereadID: rereadID) }
    private var index: Int { min(max(progress?.paragraphIndex ?? 0, 0), article.paragraphs.count - 1) }
    private var paragraph: ArticleParagraph { article.paragraphs[index] }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Button("上一段") { move(-1) }.disabled(index == 0)
                Spacer()
                Text("第 \(index + 1) / \(article.paragraphs.count) 段").font(.subheadline)
                    .accessibilityIdentifier("articles.readingPosition")
                Spacer()
                Button("下一段") { move(1) }.disabled(index + 1 == article.paragraphs.count)
            }
            MolaCard {
                ArticleParagraphText(store: store, paragraph: paragraph)
                ArticleParagraphNotes(paragraph: paragraph)
            }.id(paragraph.id)
            ArticleNarrationControls(article: article, paragraphID: paragraph.id)
            if !expressions.isEmpty {
                MolaCard {
                    Text("重点词与表达").font(.headline)
                    ForEach(expressions) { expression in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(expression.text).font(.subheadline.bold())
                            Text(expression.note).font(.footnote).foregroundStyle(MolaTheme.muted)
                            let saved = ArticleUseCases.savedItem(for: expression, article: article, in: store)
                            let kind = expression.vocabularyEntryID == nil ? "表达" : "单词"
                            Button(saved == nil ? "收藏" + kind : "已收藏" + kind, systemImage: saved == nil ? "bookmark" : "bookmark.fill") {
                                toggle(expression, saved: saved)
                            }
                            .font(.footnote.weight(.semibold))
                            .frame(minHeight: 44)
                        }
                    }
                }
            }
            ForEach(article.grammarLinks.filter { $0.paragraphID == paragraph.id }) { link in
                if let lesson = GrammarCatalog.lesson(id: link.lessonID) {
                    NavigationLink {
                        GrammarLessonDestination(store: store, lessonID: link.lessonID)
                    } label: {
                        MolaCard {
                            MolaRow(lesson.title, subtitle: link.explanation, icon: "text.book.closed")
                        }
                    }.buttonStyle(.plain)
                }
            }
            if let notice { ResourceNotice(text: notice, isError: false) }
            if let error { ResourceNotice(text: error, isError: true) }
            if index + 1 == article.paragraphs.count {
                ArticleQuestions(store: store, article: article, rereadID: rereadID)
                if progress?.completedAt != nil {
                    Label(rereadID == nil ? "阅读已完成" : "本次重读已完成", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(MolaTheme.brand)
                } else {
                    MolaButton(rereadID == nil ? "我已读完" : "完成本次重读", icon: "checkmark") {
                        do { try ArticleUseCases.completeReading(article, rereadID: rereadID, in: store); error = nil }
                        catch { self.error = error.localizedDescription }
                    }.accessibilityIdentifier("articles.completeReading")
                    Text("理解题可选做。点击后记录阅读完成，朗读单独记录。")
                        .font(.caption).foregroundStyle(MolaTheme.muted)
                }
            }
        }
    }

    private var expressions: [ArticleExpression] { article.expressions.filter { $0.paragraphID == paragraph.id } }
    private func move(_ offset: Int) {
        ArticleNarrationPlayer.shared.stop()
        do { try ArticleUseCases.move(to: index + offset, article: article, rereadID: rereadID, in: store); error = nil; notice = nil }
        catch { self.error = error.localizedDescription }
    }
    private func toggle(_ expression: ArticleExpression, saved: StudyExpression?) {
        do {
            if let saved {
                try FavoriteUseCases.remove(saved, in: store)
                notice = "已取消收藏"
            } else {
                _ = try ArticleUseCases.save(expression, article: article, in: store)
                notice = expression.vocabularyEntryID == nil ? "表达已收藏" : "单词已收藏"
            }
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

private struct ArticleQuestions: View {
    let store: StudyStore
    let article: ArticleContent
    let rereadID: UUID?
    @State private var error: String?
    private var progress: ArticleProgress? { store.state.articles.progress(for: article, rereadID: rereadID) }

    var body: some View {
        MolaCard {
            Text("理解小题 · 可选").font(.headline)
            ForEach(article.questions) { question in
                VStack(alignment: .leading, spacing: 9) {
                    Text(question.prompt).font(.subheadline.bold())
                    ForEach(question.options.indices, id: \.self) { index in
                        Button {
                            do {
                                try ArticleUseCases.answer(questionID: question.id, option: index, article: article, rereadID: rereadID, in: store)
                                error = nil
                            }
                            catch { self.error = error.localizedDescription }
                        } label: {
                            HStack(alignment: .top) {
                                Image(systemName: progress?.answers[question.id] == index ? "checkmark.circle.fill" : "circle")
                                Text(question.options[index]).multilineTextAlignment(.leading)
                            }.font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain).padding(.vertical, 4)
                    }
                    if progress?.revealedQuestionIDs.contains(question.id) == true {
                        Text(progress?.answers[question.id] == question.correctIndex ? "回答正确" : "可以再对照原文")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(MolaTheme.brand)
                        Text("答案：\(question.options[question.correctIndex])").font(.footnote)
                        Text("原文依据：\(question.evidence)").font(.footnote).textSelection(.enabled)
                        Text(question.explanation).font(.footnote).foregroundStyle(MolaTheme.muted)
                        Button("返回依据段落") {
                            guard let index = article.paragraphs.firstIndex(where: { $0.id == question.evidenceParagraphID }) else { return }
                            do { try ArticleUseCases.move(to: index, article: article, rereadID: rereadID, in: store) }
                            catch { self.error = error.localizedDescription }
                        }.font(.footnote.weight(.semibold))
                    }
                }.padding(.vertical, 8)
            }
            if let error { ResourceNotice(text: error, isError: true) }
        }
    }
}
