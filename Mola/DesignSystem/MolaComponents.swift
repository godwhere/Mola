import SwiftUI

struct MolaListScreen<Content: View>: View {
    let title: String
    var section: MolaSection = .foundation
    var cover: String?
    var subtitle: String?
    var isRoot = false
    var hidesHeading = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        List {
            if !hidesHeading {
                Section {
                    MolaPageHeading(title: title, subtitle: subtitle, section: section, cover: cover)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            }
            content().listRowBackground(MolaTheme.surface)
        }
        .environment(\.molaSection, section)
        .listStyle(.insetGrouped)
        .listSectionSpacing(14)
        .environment(\.defaultMinListRowHeight, 46)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(isRoot && !hidesHeading ? .hidden : .visible, for: .navigationBar)
        .molaPageBackground()
    }
}

private extension EnvironmentValues {
    @Entry var molaRowTitleFont: Font = .body.weight(.semibold)
}

struct MolaSubjectDirectory<Content: View>: View {
    let title: String
    let section: MolaSection
    let cover: String
    var editingSearch = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        MolaListScreen(title: title, section: section, hidesHeading: true) {
            if !editingSearch { Section { FoundationDirectoryHeading(title: title) } }
            content()
                .environment(\.molaRowTitleFont, .system(.headline, design: .serif))
        }
        .modifier(FoundationDirectoryCover(title: title, image: cover, editing: editingSearch, searchTitle: title))
    }
}

struct MolaScreen<Content: View>: View {
    var title: String?
    var subtitle: String?
    var section: MolaSection = .foundation
    var cover: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let title {
                    MolaPageHeading(title: title, subtitle: subtitle, section: section, cover: cover)
                }
                content()
            }
            .frame(maxWidth: 580, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .environment(\.molaSection, section)
        .scrollDismissesKeyboard(.interactively)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .molaPageBackground()
    }
}

struct MolaPageHeading: View {
    let title: String
    var subtitle: String?
    let section: MolaSection
    var cover: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if let cover, typeSize < .xxLarge {
            captions
                .foregroundStyle(Color(red: 0.10, green: 0.20, blue: 0.16))
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 125)
                .padding(.leading, 24)
            .frame(minHeight: 128)
            .background {
                Image(cover).resizable().scaledToFill().accessibilityHidden(true)
            }
            .clipShape(RoundedRectangle(cornerRadius: 9))
        } else {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    Capsule().fill(section.ink).frame(width: 34, height: 4).accessibilityHidden(true)
                    captions
                }
                Spacer(minLength: 4)
                if !typeSize.isAccessibilitySize {
                    MolaIconTile(icon: section.icon, tint: section.tint, ink: section.ink, size: 46)
                }
            }
            .foregroundStyle(MolaTheme.paperInk)
            .padding(.vertical, 5)
        }
    }

    private var captions: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .tracking(-0.6)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle).font(.subheadline).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct MolaIconTile: View {
    let icon: String
    let tint: Color
    let ink: Color
    var size: CGFloat = 38

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: size * 0.46, weight: .medium))
            .foregroundStyle(ink)
            .frame(width: size, height: size)
            .background(tint, in: RoundedRectangle(cornerRadius: size * 0.26))
            .accessibilityHidden(true)
    }
}

struct MolaCard<Content: View>: View {
    let tint: Color
    @ViewBuilder let content: Content

    init(tint: Color = MolaTheme.surface, @ViewBuilder content: () -> Content) {
        self.tint = tint
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .foregroundStyle(MolaTheme.ink)
        .background(tint, in: RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(MolaTheme.line.opacity(0.7), lineWidth: 0.7).allowsHitTesting(false) }
    }
}

struct MolaButton: View {
    let title: String
    let icon: String?
    let action: () -> Void

    init(_ title: String, icon: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            MolaActionLabel(title, icon: icon)
        }
        .buttonStyle(MolaActionStyle(prominent: true))
    }
}

struct MolaSecondaryButton: View {
    let title: String
    let icon: String?
    let action: () -> Void

    init(_ title: String, icon: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            MolaActionLabel(title, icon: icon)
        }
        .buttonStyle(MolaActionStyle(prominent: false))
    }
}

struct MolaActionLabel: View {
    let title: String
    let icon: String?

    init(_ title: String, icon: String? = nil) {
        self.title = title
        self.icon = icon
    }

    var body: some View {
        if let icon {
            Label(title, systemImage: icon)
        } else {
            Text(title)
        }
    }
}

struct MolaActionStyle: ButtonStyle {
    var prominent = true
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 46)
            .foregroundStyle(prominent ? MolaTheme.actionText : MolaTheme.paperInk)
            .background(prominent ? MolaTheme.actionFill : MolaTheme.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                if !prominent {
                    RoundedRectangle(cornerRadius: 12).strokeBorder(MolaTheme.line)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 12))
            .opacity(enabled ? (configuration.isPressed ? 0.78 : 1) : 0.45)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

struct MolaRow: View {
    let title: String
    let subtitle: String?
    let icon: String
    let detail: String?
    let showsChevron: Bool
    let section: MolaSection?
    @Environment(\.molaSection) private var inheritedSection
    @Environment(\.molaRowTitleFont) private var titleFont

    init(_ title: String, subtitle: String? = nil, icon: String, detail: String? = nil, showsChevron: Bool = true, section: MolaSection? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.detail = detail
        self.showsChevron = showsChevron
        self.section = section
    }

    var body: some View {
        HStack(spacing: 11) {
            MolaIconTile(icon: icon, tint: (section ?? inheritedSection).tint, ink: (section ?? inheritedSection).ink)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(titleFont).foregroundStyle(MolaTheme.ink)
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(MolaTheme.muted)
                }
            }
            Spacer(minLength: 4)
            if let detail {
                Text(detail).font(.subheadline).foregroundStyle(MolaTheme.muted)
            }
            if showsChevron {
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(MolaTheme.muted)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 44)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct MolaBrandSymbol: View {
    let size: CGFloat

    var body: some View {
        Image("MolaBrandMark")
            .renderingMode(.template)
            .resizable()
            .foregroundStyle(MolaTheme.paperInk)
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct MolaMetric: View {
    let value: String
    let title: String

    var body: some View {
        VStack(spacing: 4) {
            Text(value).font(.title2.bold()).accessibilityHidden(true)
            Text(title).font(.caption).foregroundStyle(MolaTheme.muted)
        }
        .frame(maxWidth: .infinity, minHeight: 64)
        .padding(.vertical, 8)
        .foregroundStyle(MolaTheme.ink)
        .background(MolaTheme.pale, in: RoundedRectangle(cornerRadius: 13))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }
}
