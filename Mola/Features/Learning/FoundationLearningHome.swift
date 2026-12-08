import SwiftUI

struct FoundationLearningHome: View {
    let store: StudyStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 8) {
                    MolaBrandSymbol(size: 33)
                    Text(verbatim: "Mola")
                        .font(.system(.title, design: .serif, weight: .semibold))
                        .tracking(-0.9)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Mola")
                Text("基础学习")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                VStack(spacing: 12) {
                    ForEach(FoundationBook.allCases) { book in
                        NavigationLink {
                            bookDestination(book)
                                .toolbar(.visible, for: .navigationBar)
                        } label: {
                            FoundationBookCover(book: book)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(book.title)
                        .accessibilityHint(book.subtitle)
                        .accessibilityIdentifier("foundation.\(book.rawValue)")
                    }
                }
            }
            .foregroundStyle(MolaTheme.paperInk)
            .padding(.horizontal, 18)
            .padding(.top, 18)
            .padding(.bottom, 22)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background(MolaTheme.paper.ignoresSafeArea())
        .navigationTitle("基础学习")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
    }

    @ViewBuilder
    private func bookDestination(_ book: FoundationBook) -> some View {
        switch book {
        case .vocabulary: VocabularyWordList(store: store)
        case .grammar: GrammarHome(store: store)
        case .articles: ArticleHome(store: store)
        }
    }


}

private enum FoundationBook: String, CaseIterable, Identifiable {
    case vocabulary, grammar, articles
    var id: Self { self }

    var title: String {
        switch self {
        case .vocabulary: "单词表"
        case .grammar: "语法"
        case .articles: "文章"
        }
    }

    var subtitle: String {
        switch self {
        case .vocabulary: "查词、听音、学用法"
        case .grammar: "学规则、看例句、做练习"
        case .articles: "分级阅读与朗读"
        }
    }

    var imageName: String {
        switch self {
        case .vocabulary: "FoundationVocabularyCover"
        case .grammar: "FoundationGrammarCover"
        case .articles: "FoundationArticleCover"
        }
    }

    // The printed covers stay light in both appearances.
    var ink: Color {
        switch self {
        case .vocabulary: Color(red: 0.08, green: 0.18, blue: 0.13)
        case .grammar: Color(red: 0.29, green: 0.13, blue: 0.24)
        case .articles: Color(red: 0.06, green: 0.23, blue: 0.24)
        }
    }
}

private struct FoundationBookCover: View {
    let book: FoundationBook
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .title) private var titleSize: CGFloat = 31

    var body: some View {
        if typeSize >= .xxLarge {
            VStack(alignment: .leading, spacing: 8) {
                coverArt
                captions
                    .foregroundStyle(MolaTheme.paperInk)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MolaTheme.surface, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        } else {
            coverArt
                .overlay {
                    GeometryReader { geometry in
                        captions
                            .foregroundStyle(book.ink)
                            .frame(width: geometry.size.width * (book == .grammar ? 0.53 : 0.48),
                                   height: geometry.size.height, alignment: .leading)
                            .padding(.leading, geometry.size.width * 0.09)
                    }
                }
                .contentShape(Rectangle())
        }
    }

    private var coverArt: some View {
        Image(book.imageName)
            .resizable()
            .aspectRatio(130.0 / 53, contentMode: .fit)
            .accessibilityHidden(true)
    }

    private var captions: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(book.title).font(.system(size: titleSize, weight: .bold))
            Text(book.subtitle).font(.subheadline.weight(.medium))
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
