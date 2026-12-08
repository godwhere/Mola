import SwiftUI

struct FavoriteButton: View {
    let store: StudyStore
    let item: StudyExpression
    let title: String
    var identifier = "favorite.toggle"
    @State private var issue: String?

    var body: some View {
        let saved = item.favoriteTarget.map { FavoriteUseCases.contains($0, in: store) } == true
        MolaSecondaryButton(saved ? "已收藏\(title)" : "收藏\(title)", icon: saved ? "bookmark.fill" : "bookmark") {
            do {
                try FavoriteUseCases.toggle(item, in: store)
                issue = nil
            } catch { issue = error.localizedDescription }
        }
        .accessibilityHint(saved ? "轻点取消收藏" : "保存到收藏页")
        .accessibilityValue(saved ? "已收藏" : "未收藏")
        .accessibilityIdentifier(identifier)
        LearningInlineIssue(error: issue)
    }
}

struct FavoritesHome: View {
    let store: StudyStore
    @State private var filter: FavoriteKind?
    @State private var query = ""
    @State private var editingSearch = false
    @State private var openedItem: StudyExpression?
    @State private var showsItem = false
    @State private var adding = false
    @State private var issue: String?

    init(store: StudyStore, initialFilter: FavoriteKind? = nil) {
        self.store = store
        _filter = State(initialValue: initialFilter)
    }

    var body: some View {
        let saved = FavoriteUseCases.items(in: store)
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = saved.filter { item in
            (filter == nil || filter == item.kind) && (needle.isEmpty || [item.text, item.note, item.displaySource]
                .contains { $0.localizedCaseInsensitiveContains(needle) })
        }
        MolaListScreen(title: "收藏", section: .collection, cover: "CollectionCover",
                       subtitle: "\(saved.count) 项已收藏", hidesHeading: editingSearch) {
            Section {
                MolaDirectorySearchBar(prompt: "搜索收藏", identifier: "favorites.search",
                                       text: $query, editing: $editingSearch) {
                    Menu {
                        categoryOption(nil)
                        ForEach(FavoriteKind.allCases) { categoryOption($0) }
                    } label: {
                        MolaCompactMenuLabel(value: filter?.rawValue ?? "全部收藏")
                    }
                    .buttonStyle(.plain).menuIndicator(.hidden)
                    .accessibilityLabel("收藏分类").accessibilityValue(filter?.rawValue ?? "全部收藏")
                    .accessibilityIdentifier("favorites.categories")
                    Button { adding = true } label: {
                        Image(systemName: "plus").font(.title3.weight(.semibold)).frame(width: 44, height: 44)
                            .background(MolaSection.collection.tint, in: Circle())
                    }
                    .foregroundStyle(MolaSection.collection.ink).buttonStyle(.plain)
                    .accessibilityLabel("添加表达").accessibilityIdentifier("favorites.add")
                }
            }
            Section {
                if matches.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        Image(systemName: "bookmark").font(.title2).foregroundStyle(MolaTheme.brand)
                        Text(saved.isEmpty ? "还没有收藏" : "没有匹配的收藏").font(.headline)
                        Text(saved.isEmpty ? "在词条、例句或文章上轻点书签，下次就能在这里找到。" : "可以换个分类或搜索词。")
                            .font(.subheadline).foregroundStyle(MolaTheme.muted)
                    }
                    .padding(.vertical, 8)
                } else {
                    ForEach(matches) { item in
                        Button {
                            MolaDirectorySearchField.finishEditing($editingSearch)
                            openedItem = item
                            showsItem = true
                        } label: {
                            MolaRow(item.text, subtitle: subtitle(for: item),
                                    icon: item.kind.icon, section: .collection)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("favorites.item.\(item.id.uuidString)")
                        .swipeActions {
                            Button("取消收藏", systemImage: "bookmark.slash", role: .destructive) {
                                do { try FavoriteUseCases.remove(item, in: store) }
                                catch { issue = error.localizedDescription }
                            }
                        }
                    }
                }
            }
            if let issue { LearningInlineIssue(error: issue) }
        }
        .onDisappear { MolaDirectorySearchField.finishEditing($editingSearch) }
        .modifier(MolaDirectorySearchNavigation(editing: editingSearch,
            title: query.isEmpty ? "搜索收藏" : "\(matches.count) 项收藏", identifier: "favorites.finishSearch") {
            MolaDirectorySearchField.finishEditing($editingSearch)
        })
        .navigationDestination(isPresented: $showsItem) {
            if let openedItem { FavoriteDetail(store: store, item: openedItem) }
        }
        .sheet(isPresented: $adding) { AddStudyExpression(store: store) }
    }

    private func subtitle(for item: StudyExpression) -> String {
        if case let .word(id) = item.favoriteTarget, let entry = VocabularyCatalog.entry(id: id) {
            let type = entry.referenceKind == .phrase ? "短语" : item.kind.rawValue
            return type + " · " + VocabularyDefinitionCatalog.lessonLabel(for: entry)
        }
        if case let .usage(id, usageID) = item.favoriteTarget, let entry = VocabularyCatalog.entry(id: id),
           let usages = entry.lexical?.usages, let usage = usages.first(where: { $0.id == usageID }) {
            let type = usages.count > 1 ? usage.label : item.kind.rawValue
            return type + " · " + VocabularyDefinitionCatalog.lessonLabel(for: entry)
        }
        return item.kind.rawValue + " · " + (item.note.components(separatedBy: .newlines).first ?? item.displaySource)
    }

    private func categoryOption(_ kind: FavoriteKind?) -> some View {
        let selected = filter == kind
        let title = kind?.rawValue ?? "全部收藏"
        return Button { filter = kind } label: {
            if selected { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("favorites.filter.\(kind?.rawValue ?? "all")")
    }
}

struct FavoriteDetail: View {
    let store: StudyStore
    let item: StudyExpression
    @Environment(\.dismiss) private var dismiss
    @State private var issue: String?

    @ViewBuilder var body: some View {
        switch item.favoriteTarget {
        case let .word(id):
            word(id, usage: nil)
        case let .usage(id, usage):
            word(id, usage: usage)
        case let .resourceLink(id):
            ResourceDetailView(store: store, resourceID: id)
        case let .article(id, version):
            if let article = store.state.articles.progress.first(where: { $0.article.id == id && $0.article.version == version })?.article
                ?? ArticleCatalog.articles.first(where: { $0.id == id && $0.version == version }) {
                ArticleDetail(store: store, article: article)
            } else { snapshot }
        case let .writingModel(id, version):
            if let task = WritingCatalog.tasks.first(where: { $0.id == id && $0.version == version }) {
                WritingModelEssayDetail(store: store, task: task)
            } else { snapshot }
        case let .speakingModel(id, version, kind):
            if let task = SpeakingCatalog.task(id: id, version: version, kind: kind) {
                SpeakingModelFavoriteDetail(store: store, cue: task.cue, kind: task.kind)
            } else { snapshot }
        case let .listeningQuestion(id):
            if let attempt = store.state.learning.attempts.first(where: { $0.id == id }) {
                ListeningAnalysis(store: store, attempt: attempt)
            } else { snapshot }
        case let .readingQuestion(attemptID, questionID):
            if let attempt = store.state.reading.attempts.first(where: { $0.id == attemptID }),
               let index = attempt.run.set.questions.firstIndex(where: { $0.id == questionID }) {
                ReadingQuestionAnalysis(store: store, attempt: attempt, question: attempt.run.set.questions[index], number: index + 1)
            } else { snapshot }
        case nil: snapshot
        }
    }

    @ViewBuilder private func word(_ id: String, usage: String?) -> some View {
        if let entry = VocabularyCatalog.entry(id: id), usage == nil || entry.lexical?.usages.contains(where: { $0.id == usage }) == true {
            VocabularyReferenceDetail(store: store, entries: [entry], index: 0,
                                      preferredAccent: store.state.vocabulary.settings.preferredAccent, usageID: usage)
        } else { snapshot }
    }

    private var snapshot: some View {
        MolaScreen(title: item.text, subtitle: item.kind.rawValue, section: .collection) {
            MolaCard {
                if !item.note.isEmpty { Text(item.note).lineSpacing(4).textSelection(.enabled) }
                Label(item.displaySource, systemImage: "text.book.closed").font(.footnote).foregroundStyle(MolaTheme.muted)
            }
            if let sourceID = item.sourceActivityID {
                if let article = store.state.articles.progress.first(where: { $0.id == sourceID })?.article {
                    NavigationLink("查看原文") { ArticleDetail(store: store, article: article) }.buttonStyle(MolaActionStyle(prominent: false))
                } else if let activity = store.state.activity.first(where: { $0.id == sourceID }) {
                    NavigationLink("查看来源记录") { StudyActivityDetail(store: store, activity: activity) }.buttonStyle(MolaActionStyle(prominent: false))
                }
            }
            MolaSecondaryButton("取消收藏", icon: "bookmark.slash") {
                do { try FavoriteUseCases.remove(item, in: store); dismiss() }
                catch { issue = error.localizedDescription }
            }
            LearningInlineIssue(error: issue)
        }
    }
}
