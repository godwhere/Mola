import Foundation

enum FavoriteTarget: Codable, Hashable, Sendable {
    case word(String)
    case usage(entryID: String, usageID: String)
    case article(id: String, version: Int)
    case writingModel(id: String, version: Int)
    case speakingModel(id: String, version: Int, kind: SpeakingTaskKind)
    case listeningQuestion(UUID)
    case readingQuestion(attemptID: UUID, questionID: String)
    case resourceLink(UUID)
}

enum FavoriteKind: String, CaseIterable, Identifiable {
    case word = "单词", usage = "用法", expression = "表达", article = "文章", model = "范文", question = "题目", link = "网页"
    var id: Self { self }

    var icon: String {
        switch self {
        case .word: "character.book.closed"
        case .usage: "text.quote"
        case .expression: "quote.bubble"
        case .article: "book.pages"
        case .model: "text.book.closed"
        case .question: "list.clipboard"
        case .link: "link"
        }
    }
}

extension StudyExpression {
    static let legacyWordPrefix = "雅思魔啦 · 单词收藏 · "

    var favoriteTarget: FavoriteTarget? {
        if let target { return target }
        guard sourceTitle.hasPrefix(Self.legacyWordPrefix) else { return nil }
        return .word(String(sourceTitle.dropFirst(Self.legacyWordPrefix.count)))
    }

    var kind: FavoriteKind {
        switch favoriteTarget {
        case .word: .word
        case .usage: .usage
        case .article: .article
        case .writingModel, .speakingModel: .model
        case .listeningQuestion, .readingQuestion: .question
        case .resourceLink: .link
        case nil: .expression
        }
    }

    var displaySource: String { sourceTitle.hasPrefix(Self.legacyWordPrefix) ? "单词表" : sourceTitle }

    // Used to display the private resource. Its address and title stay in the resource archive.
    static func resourceLink(_ resource: PersonalResource) -> Self {
        Self(id: resource.id, text: resource.title, note: resource.source.address,
             sourceTitle: "我的资源库", sourceActivityID: nil, createdAt: resource.addedAt, target: .resourceLink(resource.id))
    }

    static func word(_ entry: VocabularyEntry, at date: Date = .now) -> Self {
        Self(id: UUID(), text: entry.text, note: "\(entry.meaning)\n\(entry.example)\n\(entry.translation)",
             sourceTitle: "单词表", sourceActivityID: nil, createdAt: date, target: .word(entry.id))
    }

    static func usage(_ usage: VocabularyUsage, of entry: VocabularyEntry) -> Self {
        Self(id: UUID(), text: entry.text, note: "\(usage.label)\n\(usage.example)\n\(usage.translation)",
             sourceTitle: "词条用法", sourceActivityID: nil, createdAt: .now, target: .usage(entryID: entry.id, usageID: usage.id))
    }

    static func article(_ article: ArticleContent) -> Self {
        Self(id: UUID(), text: article.title, note: "\(article.difficulty.rawValue) · \(article.topic.title) · \(article.wordCount) 词",
             sourceTitle: article.sourceName, sourceActivityID: nil, createdAt: .now, target: .article(id: article.id, version: article.version))
    }

    static func writingModel(_ task: WritingTask) -> Self {
        Self(id: UUID(), text: task.title, note: task.taskLabel, sourceTitle: "写作范文",
             sourceActivityID: nil, createdAt: .now, target: .writingModel(id: task.id, version: task.version))
    }

    static func speakingModel(_ cue: SpeakingCue, kind: SpeakingTaskKind) -> Self {
        Self(id: UUID(), text: cue.title, note: "口语 · " + kind.title, sourceTitle: "口语参考回答",
             sourceActivityID: nil, createdAt: .now, target: .speakingModel(id: cue.id, version: cue.version, kind: kind))
    }
}

@MainActor
enum FavoriteUseCases {
    static func items(in store: StudyStore) -> [StudyExpression] {
        // Earlier word-group exercises also wrote missed answers into the expression table.
        let exerciseSources = Set(VocabularyCatalog.groups.map(\.source) + store.state.vocabulary.runs.map { $0.group.source })
        var seen = Set<FavoriteTarget>()
        let resources = store.state.resources
        let links = resources.items.filter(resources.isBookmarked).map(StudyExpression.resourceLink)
        return (store.state.learning.expressions + links).sorted {
            $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt > $1.createdAt
        }.filter { item in
            guard let target = item.favoriteTarget else { return item.sourceActivityID == nil || !exerciseSources.contains(item.sourceTitle) }
            return seen.insert(target).inserted
        }
    }

    static func contains(_ target: FavoriteTarget, in store: StudyStore) -> Bool {
        if case let .resourceLink(id) = target {
            let resources = store.state.resources
            return resources.items.contains { $0.id == id && resources.isBookmarked($0) }
        }
        return store.state.learning.expressions.contains { $0.favoriteTarget == target }
    }

    @discardableResult
    static func save(_ items: [StudyExpression], in store: StudyStore) throws -> Int {
        var targets = Set(store.state.learning.expressions.compactMap(\.favoriteTarget))
        let resources = store.state.resources
        let removedLinks = Set(resources.items.lazy.filter { $0.kind == .link && !resources.isBookmarked($0) }.map(\.id))
        let additions = items.filter { item in
            guard let target = item.favoriteTarget else { return false }
            if case let .resourceLink(id) = target, !removedLinks.contains(id) { return false }
            return targets.insert(target).inserted
        }
        guard !additions.isEmpty else { return 0 }
        try store.update { state in
            for item in additions {
                if case let .resourceLink(id) = item.favoriteTarget {
                    state.resources.unbookmarkedLinkIDs?.remove(id)
                } else {
                    state.learning.expressions.append(item)
                }
            }
            if state.resources.unbookmarkedLinkIDs?.isEmpty == true { state.resources.unbookmarkedLinkIDs = nil }
        }
        return additions.count
    }

    static func remove(_ item: StudyExpression, in store: StudyStore) throws {
        if case let .resourceLink(id) = item.favoriteTarget {
            guard contains(.resourceLink(id), in: store) else { return }
            try store.update { state in
                var removed = state.resources.unbookmarkedLinkIDs ?? []
                removed.insert(id)
                state.resources.unbookmarkedLinkIDs = removed
            }
            return
        }
        try store.update { state in
            state.learning.expressions.removeAll {
                if let target = item.favoriteTarget { return $0.favoriteTarget == target }
                return $0.id == item.id
            }
        }
    }

    static func toggle(_ item: StudyExpression, in store: StudyStore) throws {
        guard let target = item.favoriteTarget else { return }
        if contains(target, in: store) { try remove(item, in: store) }
        else { try save([item], in: store) }
    }
}
