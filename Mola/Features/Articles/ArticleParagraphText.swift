import SwiftUI
import UIKit

struct ArticleParagraphText: View {
    let store: StudyStore
    let paragraph: ArticleParagraph
    var lookupEnabled = true
    var showsWordMenu = true
    var pointSize: CGFloat?
    var lineSpacing: CGFloat = 6
    @ScaledMetric(relativeTo: .body) private var standardSize: CGFloat = 17
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var selection: Word?

    private struct Word: Identifiable {
        let id: String
    }

    var body: some View {
        if lookupEnabled {
            let linked = ArticleWordText(paragraph.text)
            VStack(alignment: .leading, spacing: 3) {
                ArticleLinkedParagraph(paragraph: paragraph, words: linked, pointSize: pointSize ?? standardSize,
                                       lineSpacing: lineSpacing, open: open)
                if showsWordMenu || voiceOver {
                    Menu {
                        ForEach(linked.words, id: \.self) { word in
                            Button(word) { open(word) }
                                .accessibilityIdentifier("articles.lookup.word.\(word.lowercased())")
                        }
                    } label: {
                        Label("点词查义", systemImage: "character.book.closed")
                            .font(.footnote.weight(.semibold))
                            .frame(minHeight: 44)
                    }
                    .tint(MolaTheme.brand)
                    .accessibilityLabel("查词")
                    .accessibilityHint("从当前段落选择英文单词")
                    .accessibilityIdentifier("articles.lookup.words.\(paragraph.id)")
                }
            }
            .sheet(item: $selection) { word in
                ArticleLookupSheet(word: word.id, store: store)
            }
        } else {
            Text(verbatim: paragraph.text)
                .font(.system(.body, design: .serif))
                .lineSpacing(6)
                .foregroundStyle(MolaTheme.paperInk)
                .textSelection(.enabled)
        }
    }

    private func open(_ word: String) {
        let narration = ArticleNarrationPlayer.shared
        if narration.phase == .playing { narration.pauseOrResume() }
        selection = Word(id: word)
    }
}

struct ArticleParagraphNotes: View {
    let paragraph: ArticleParagraph

    var body: some View {
        DisclosureGroup("译文与说明") {
            VStack(alignment: .leading, spacing: 10) {
                Text(paragraph.translation)
                Text(paragraph.note).foregroundStyle(MolaTheme.muted)
            }
            .padding(.top, 8)
        }
        .font(.subheadline)
        .accessibilityIdentifier("articles.notes.\(paragraph.id)")
    }
}

private struct ArticleLinkedParagraph: UIViewRepresentable {
    let paragraph: ArticleParagraph
    let words: ArticleWordText
    let pointSize: CGFloat
    let lineSpacing: CGFloat
    let open: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.isAccessibilityElement = true
        view.accessibilityTraits = .staticText
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        // Keep the current selection intact while the reader saves a new scroll position.
        guard view.text != paragraph.text || view.font?.pointSize != pointSize || context.coordinator.spacing != lineSpacing else { return }
        let text = NSMutableAttributedString(attributedString: NSAttributedString(words.linkedText))
        let descriptor = UIFont.systemFont(ofSize: pointSize).fontDescriptor
        let font = UIFont(descriptor: descriptor.withDesign(.serif) ?? descriptor, size: pointSize)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        let ink = UIColor(MolaTheme.paperInk)
        text.addAttributes([.font: font, .foregroundColor: ink, .paragraphStyle: style],
                           range: NSRange(location: 0, length: text.length))
        view.linkTextAttributes = [.foregroundColor: ink, .underlineStyle: 0]
        view.attributedText = text
        view.accessibilityLabel = paragraph.text
        view.accessibilityIdentifier = "articles.reader.paragraph." + paragraph.id
        context.coordinator.spacing = lineSpacing
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        let fit = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(fit.height))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ArticleLinkedParagraph
        var spacing: CGFloat?
        init(_ parent: ArticleLinkedParagraph) { self.parent = parent }

        func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
            guard case let .link(url) = textItem.content, let word = parent.words.word(for: url) else { return defaultAction }
            return UIAction { [weak self] _ in self?.parent.open(word) }
        }
    }
}

struct ArticleLookupSheet: View {
    let word: String
    let store: StudyStore
    @State private var matches: [VocabularyEntry]?
    @State private var showsSystemDictionary = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let matches {
                    if matches.count == 1 {
                        detail(matches, index: 0)
                    } else if matches.isEmpty {
                        ContentUnavailableView {
                            Label("词库暂未收录", systemImage: "text.magnifyingglass")
                        } description: {
                            Text("可以在单词表中查找原形或其他拼写。")
                        } actions: {
                            if UIReferenceLibraryViewController.dictionaryHasDefinition(forTerm: word) {
                                Button("查看系统词典") { showsSystemDictionary = true }
                            }
                            NavigationLink("打开单词表") { VocabularyWordList(store: store) }
                        }
                        .accessibilityIdentifier("articles.lookup.empty")
                    } else {
                        MolaListScreen(title: "选择词义", section: .vocabulary) {
                            Section("词义与原形") {
                                ForEach(Array(matches.enumerated()), id: \.element.id) { index, entry in
                                    NavigationLink {
                                        detail(matches, index: index)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(entry.text).font(.headline)
                                            Text(VocabularyDefinitionCatalog.lessonLabel(for: entry))
                                                .font(.subheadline).foregroundStyle(MolaTheme.muted)
                                        }
                                    }
                                }
                            }
                        }
                    }
                } else {
                    ProgressView("正在查词").tint(MolaTheme.brand)
                }
            }
            .molaPageBackground()
            .navigationTitle(Text(verbatim: word))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .accessibilityIdentifier("articles.lookup.close")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .sheet(isPresented: $showsSystemDictionary) { ArticleSystemDefinition(word: word) }
        .task(id: word) {
            let spelling = word
            let found = await Task.detached(priority: .userInitiated) {
                ArticleVocabularyLookup.entries(for: spelling)
            }.value
            if !Task.isCancelled { matches = found }
        }
    }

    private func detail(_ entries: [VocabularyEntry], index: Int) -> some View {
        VocabularyReferenceDetail(store: store, entries: entries, index: index,
                                  preferredAccent: store.state.vocabulary.settings.preferredAccent,
                                  showsStudyPlanAction: true)
    }
}

private struct ArticleSystemDefinition: UIViewControllerRepresentable {
    let word: String
    func makeUIViewController(context: Context) -> UIReferenceLibraryViewController {
        UIReferenceLibraryViewController(term: word)
    }
    func updateUIViewController(_ controller: UIReferenceLibraryViewController, context: Context) {}
}
