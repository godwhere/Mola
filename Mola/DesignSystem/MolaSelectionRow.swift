import SwiftUI

/// A single native menu with room for both a field name and its selected value.
struct MolaSelectionRow<Selection: Hashable, Options: View>: View {
    let title: String
    let value: String
    @Binding var selection: Selection
    @ViewBuilder let options: () -> Options
    @Environment(\.molaSection) private var section

    init(_ title: String, value: String, selection: Binding<Selection>, @ViewBuilder options: @escaping () -> Options) {
        self.title = title
        self.value = value
        _selection = selection
        self.options = options
    }

    var body: some View {
        Menu {
            Picker(title, selection: $selection, content: options)
                .pickerStyle(.inline)
        } label: {
            HStack(spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        fieldName.fixedSize()
                        Spacer(minLength: 2)
                        selectedValue.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        fieldName
                        selectedValue.fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(section.ink)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .background(MolaTheme.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(MolaTheme.line, lineWidth: 1).allowsHitTesting(false) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }

    private var fieldName: some View {
        Text(title).font(.subheadline).foregroundStyle(MolaTheme.muted)
    }

    private var selectedValue: some View {
        Text(value).font(.body.weight(.medium)).foregroundStyle(MolaTheme.ink)
    }
}

struct MolaMenuChipLabel: View {
    let title: String
    var selected = false

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
            Image(systemName: "chevron.down")
                .font(.caption2.weight(.semibold))
                .accessibilityHidden(true)
        }
        .font(.subheadline.weight(selected ? .semibold : .regular))
        .foregroundStyle(selected ? MolaTheme.brand : MolaTheme.ink)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(minWidth: 44, minHeight: 44)
        .background(selected ? MolaTheme.pale : MolaTheme.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(MolaTheme.line).allowsHitTesting(false) }
        .fixedSize(horizontal: true, vertical: false)
        .contentShape(Rectangle())
    }
}
