import SwiftUI

private struct DirectoryCoverBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

// The first row reserves space inside the scroller. Its cover extends behind the status and navigation bars.
struct FoundationDirectoryHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(.largeTitle, design: .rounded, weight: .bold))
            .frame(maxWidth: .infinity, minHeight: 94)
            .hidden()
            .anchorPreference(key: DirectoryCoverBounds.self, value: .bounds) { $0 }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

struct FoundationDirectoryCover: ViewModifier {
    let title: String
    let image: String
    let editing: Bool
    var searchTitle = ""
    @State private var collapsed = false
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .contentMargins(.top, editing ? 6 : 0, for: .scrollContent)
            .navigationTitle(editing ? searchTitle : (collapsed ? title : ""))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(collapsed || editing ? .visible : .hidden, for: .navigationBar)
            .overlayPreferenceValue(DirectoryCoverBounds.self) { anchor in
                GeometryReader { viewport in
                    let row = anchor.map { viewport[$0] } ?? .zero
                    let offscreen = row.maxY <= 1
                    ZStack(alignment: .top) {
                        if !editing && !offscreen {
                            let height = viewport.safeAreaInsets.top + max(row.height, row.maxY)
                            artwork(width: viewport.size.width, height: height)
                                .offset(y: row.maxY - height)
                                .accessibilityHidden(true)
                            let contrast = colorScheme == .dark ? Color.black.opacity(0.72) : Color.white.opacity(0.45)
                            LinearGradient(colors: [contrast, .clear], startPoint: .top, endPoint: .bottom)
                                .frame(height: viewport.safeAreaInsets.top)
                                .offset(y: -viewport.safeAreaInsets.top)
                                .accessibilityHidden(true)
                            Text(title)
                                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                                .foregroundStyle(Color(red: 0.10, green: 0.20, blue: 0.16))
                                .lineLimit(1).minimumScaleFactor(0.62)
                                .padding(.leading, viewport.size.width * 0.09)
                                .padding(.trailing, viewport.size.width * 0.45)
                                .frame(width: viewport.size.width, height: row.height, alignment: .leading)
                                .offset(y: row.minY)
                                .opacity(min(1, max(0, row.midY / (row.height * 0.35))))
                                .accessibilityAddTraits(.isHeader)
                                .accessibilityIdentifier("foundation.directory.cover")
                        }
                    }
                    .onChange(of: offscreen, initial: true) { collapsed = offscreen }
                }
                .allowsHitTesting(false)
            }
    }

    // Stretch only unprinted paper. The larger exam covers use different
    // insets to keep their art intact and clear of the navigation buttons.
    private func artwork(width: CGFloat, height: CGFloat) -> some View {
        let large = image == "ListeningCover" || image == "WritingCover" || image == "SpeakingCover"
        let insets = large
            ? EdgeInsets(top: 8, leading: 27, bottom: 194, trailing: 255) // 520 × 208 pt
            : EdgeInsets(top: 8, leading: 27, bottom: 149, trailing: 205) // 390 × 159 pt
        let scale = min(large ? 0.50 : 0.66, max(1, width) / (large ? 520 : 390))
        return Image(image)
            .resizable(capInsets: insets)
            .frame(width: width / scale, height: height / scale)
            .scaleEffect(scale)
            .frame(width: width, height: height)
    }
}
