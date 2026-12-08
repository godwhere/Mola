import SwiftUI

enum ArticleReaderSize: String, CaseIterable, Identifiable {
    case standard, large, extraLarge
    var id: Self { self }
    var title: String {
        switch self {
        case .standard: "跟随应用"
        case .large: "较大"
        case .extraLarge: "大字号"
        }
    }
    var scale: CGFloat {
        switch self {
        case .standard: 1
        case .large: 1.18
        case .extraLarge: 1.4
        }
    }
}

private enum ArticleReaderMark: Hashable { case title, paragraph(String), end }
private struct ArticleReaderOffsets: PreferenceKey {
    static let defaultValue: [ArticleReaderMark: CGFloat] = [:]
    static func reduce(value: inout [ArticleReaderMark: CGFloat], nextValue: () -> [ArticleReaderMark: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

struct ArticleContinuousReader: View {
    let store: StudyStore
    let article: ArticleContent
    let textSize: ArticleReaderSize
    var rereadID: UUID?
    @ScaledMetric(relativeTo: .body) private var baseSize: CGFloat = 20
    @State private var previousTop: CGFloat?
    @State private var followsUserScroll = false
    @State private var issue: String?

    private var progress: ArticleProgress? { store.state.articles.progress(for: article, rereadID: rereadID) }
    private var fontSize: CGFloat { baseSize * textSize.scale }

    var body: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 25) {
                        VStack(alignment: .leading, spacing: 9) {
                            Capsule().fill(MolaSection.articles.ink).frame(width: 30, height: 3)
                                .accessibilityHidden(true)
                            Text(article.title)
                                .font(.system(.largeTitle, design: .serif, weight: .semibold))
                                .foregroundStyle(MolaTheme.paperInk)
                                .accessibilityAddTraits(.isHeader)
                            Text("\(article.difficulty.rawValue) · \(article.topic.title) · \(article.wordCount) 词")
                                .font(.subheadline).foregroundStyle(MolaTheme.muted)
                        }
                        .background(mark(.title))

                        ForEach(article.paragraphs) { paragraph in
                            VStack(alignment: .leading, spacing: 9) {
                                ArticleParagraphText(store: store, paragraph: paragraph, showsWordMenu: false,
                                                     pointSize: fontSize, lineSpacing: fontSize * 0.30)
                                ArticleParagraphNotes(paragraph: paragraph)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(mark(.paragraph(paragraph.id)))
                            .id(paragraph.id)
                        }

                        VStack(alignment: .leading, spacing: 14) {
                            Divider().overlay(MolaTheme.line)
                            if let note = article.readingNote {
                                Text(note).font(.caption).foregroundStyle(MolaTheme.muted)
                            }
                            if progress?.completedAt != nil {
                                Label(rereadID == nil ? "阅读已完成" : "本次重读已完成", systemImage: "checkmark.circle.fill")
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(MolaTheme.brand)
                            } else {
                                MolaSecondaryButton(rereadID == nil ? "标记为已读" : "完成本次重读", icon: "checkmark.circle") {
                                    do { try ArticleUseCases.completeReading(article, rereadID: rereadID, in: store); issue = nil }
                                    catch { issue = error.localizedDescription }
                                }
                                .accessibilityIdentifier("articles.completeReading")
                            }
                            LearningInlineIssue(error: issue)
                        }
                        .padding(.bottom, 24)
                        .overlay(alignment: .bottom) {
                            Color.clear.frame(height: 1).background(mark(.end))
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 22)
                    .frame(maxWidth: 550, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .coordinateSpace(name: "article.reader")
                .accessibilityIdentifier("articles.reader.scroll")
                .modifier(ReaderScrollTracking { followsUserScroll = true })
                .onPreferenceChange(ArticleReaderOffsets.self) { offsets in
                    guard let top = offsets[.title] else { return }
                    guard let last = previousTop else {
                        previousTop = top
                        restorePosition(using: proxy)
                        return
                    }
                    guard abs(last - top) >= 1 else { return }
                    previousTop = top
                    guard followsUserScroll else { return }
                    let height = viewport.size.height
                    let atEnd = top < 0 && (offsets[.end] ?? .greatestFiniteMagnitude) <= height + 1
                    let index = atEnd ? article.paragraphs.indices.last : article.paragraphs.indices.last(where: {
                        (offsets[.paragraph(article.paragraphs[$0].id)] ?? .greatestFiniteMagnitude) <= height * 0.28
                    })
                    let next = index ?? 0
                    guard next != (progress?.paragraphIndex ?? 0) else { return }
                    do { try ArticleUseCases.move(to: next, article: article, rereadID: rereadID, in: store); issue = nil }
                    catch { issue = error.localizedDescription }
                }
                .onChange(of: textSize) { _, _ in restorePosition(using: proxy) }
            }
        }
    }

    private func restorePosition(using proxy: ScrollViewProxy) {
        // A short article can bottom out before its saved paragraph reaches the top.
        // Preserve that paragraph until the reader scrolls again.
        followsUserScroll = false
        guard let index = progress?.paragraphIndex, index > 0, article.paragraphs.indices.contains(index) else { return }
        proxy.scrollTo(article.paragraphs[index].id, anchor: .top)
    }

    private func mark(_ point: ArticleReaderMark) -> some View {
        GeometryReader { geometry in
            Color.clear.preference(key: ArticleReaderOffsets.self,
                                   value: [point: geometry.frame(in: .named("article.reader")).minY])
        }
    }
}

private struct ReaderScrollTracking: ViewModifier {
    let onScroll: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollPhaseChange { _, phase in
                if phase == .interacting || phase == .decelerating { onScroll() }
            }
        } else {
            content.simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { _ in onScroll() })
        }
    }
}
