import SwiftUI

enum MolaTextSize: String, CaseIterable, Identifiable {
    case compact, system, larger

    static let preferenceKey = "mola.interface.textSize"
    var id: Self { self }
    var title: String {
        switch self {
        case .compact: "较小"
        case .system: "跟随系统"
        case .larger: "较大"
        }
    }

    func adjusted(from system: DynamicTypeSize) -> DynamicTypeSize {
        let sizes = DynamicTypeSize.allCases.sorted()
        guard self != .system, let index = sizes.firstIndex(of: system) else { return system }
        let offset = self == .compact ? -2 : 2
        return sizes[min(max(0, index + offset), sizes.count - 1)]
    }
}

struct MolaTextSizeModifier: ViewModifier {
    @Environment(\.dynamicTypeSize) private var systemSize
    @AppStorage(MolaTextSize.preferenceKey) private var preference = MolaTextSize.system

    func body(content: Content) -> some View {
        content.dynamicTypeSize(preference.adjusted(from: systemSize))
    }
}
