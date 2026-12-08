import SwiftUI
import UIKit

enum MolaTheme {
    static let paper = adaptive(0xF8F8F1, 0x171F1B)
    static let paperInk = adaptive(0x193B2D, 0xE2EFDB)
    static let background = paper
    static let surface = adaptive(0xFFFDF7, 0x222C25)
    static let ink = paperInk
    static let primaryText = ink
    static let muted = adaptive(0x56665A, 0xB4C2B6)
    static let brand = adaptive(0x325F43, 0xBFDF9D)
    static let link = brand
    static let actionFill = paperInk
    static let actionText = paper
    static let lime = adaptive(0xD8EBA7, 0x3A5134)
    static let pale = adaptive(0xEDF1E3, 0x2D382D)
    static let line = adaptive(0xCFD5C7, 0x475448)
    static let blue = adaptive(0xD6EAE7, 0x273D3C)
    static let peach = adaptive(0xF5E5CC, 0x44382C)
    static let lavender = adaptive(0xEAE0EF, 0x3C3244)
    static let warning = adaptive(0x784B21, 0xF7C598)
    static let error = adaptive(0xA53634, 0xFFAFAB)

    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((hex >> 16) & 255) / 255,
                           green: CGFloat((hex >> 8) & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }
}

enum MolaSection {
    case foundation, vocabulary, grammar, articles, professional, reading, listening, writing, speaking
    case collection, profile, resources, account

    var icon: String {
        switch self {
        case .foundation: "books.vertical"
        case .vocabulary: "character.book.closed"
        case .grammar: "pencil.line"
        case .articles: "book.pages"
        case .professional: "list.clipboard"
        case .reading: "text.book.closed"
        case .listening: "headphones"
        case .writing: "pencil.and.outline"
        case .speaking: "mic"
        case .collection: "bookmark"
        case .profile: "person.text.rectangle"
        case .resources: "tray.full"
        case .account: "person.crop.circle"
        }
    }

    var tint: Color {
        switch self {
        case .grammar, .speaking: MolaTheme.lavender
        case .articles, .reading, .profile, .account: MolaTheme.blue
        case .collection, .writing: MolaTheme.peach
        case .foundation, .vocabulary: MolaTheme.lime
        case .professional, .resources, .listening: MolaTheme.pale
        }
    }

    var ink: Color {
        switch self {
        case .grammar, .speaking: MolaTheme.adaptive(0x643653, 0xE3C0D9)
        case .articles, .reading, .profile, .account: MolaTheme.adaptive(0x235A57, 0xB0DFD7)
        case .collection, .writing: MolaTheme.adaptive(0x754A27, 0xF2CF9F)
        default: MolaTheme.brand
        }
    }
}

private struct MolaSectionKey: EnvironmentKey {
    static let defaultValue = MolaSection.foundation
}

extension EnvironmentValues {
    var molaSection: MolaSection {
        get { self[MolaSectionKey.self] }
        set { self[MolaSectionKey.self] = newValue }
    }
}

extension View {
    func molaPageBackground() -> some View {
        background(MolaTheme.paper.ignoresSafeArea())
            .toolbarBackground(MolaTheme.paper, for: .navigationBar)
    }
}
