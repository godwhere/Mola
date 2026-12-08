import SwiftUI
import UIKit

struct MolaDirectorySearchField: UIViewRepresentable {
    let prompt: String
    @Binding var text: String
    @Binding var editing: Bool
    let identifier: String
    @ScaledMetric(relativeTo: .body) private var pointSize: CGFloat = 17

    init(_ prompt: String, text: Binding<String>, editing: Binding<Bool>, identifier: String) {
        self.prompt = prompt
        _text = text
        _editing = editing
        self.identifier = identifier
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text, editing: $editing) }

    static func finishEditing(_ editing: Binding<Bool>) {
        guard editing.wrappedValue else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        editing.wrappedValue = false
    }

    func makeUIView(context: Context) -> UISearchTextField {
        let field = UISearchTextField()
        field.placeholder = prompt
        field.accessibilityLabel = prompt
        field.accessibilityIdentifier = identifier
        field.accessibilityTraits.insert(.searchField)
        field.clearButtonMode = .whileEditing
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.returnKeyType = .search
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: UISearchTextField, context: Context) {
        if field.placeholder != prompt {
            field.placeholder = prompt
            field.accessibilityLabel = prompt
        }
        if field.markedTextRange == nil && field.text != text { field.text = text }
        field.font = .systemFont(ofSize: pointSize)
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        private let text: Binding<String>
        private let editing: Binding<Bool>

        init(text: Binding<String>, editing: Binding<Bool>) {
            self.text = text
            self.editing = editing
        }

        func textFieldDidBeginEditing(_ field: UITextField) { editing.wrappedValue = true }
        func textFieldDidEndEditing(_ field: UITextField) { editing.wrappedValue = false }

        @objc func changed(_ field: UISearchTextField) {
            if field.markedTextRange == nil { text.wrappedValue = field.text ?? "" }
        }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            field.resignFirstResponder()
            return true
        }
    }
}

struct MolaCompactPicker<Value: Hashable, Options: View>: View {
    let title: String
    let value: String
    @Binding var selection: Value
    @ViewBuilder let options: () -> Options

    init(_ title: String, value: String, selection: Binding<Value>, @ViewBuilder options: @escaping () -> Options) {
        self.title = title
        self.value = value
        _selection = selection
        self.options = options
    }

    var body: some View {
        Menu {
            Picker(title, selection: $selection, content: options).pickerStyle(.inline)
        } label: {
            MolaCompactMenuLabel(value: value)
        }
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }
}

struct MolaCompactMenuLabel: View {
    let value: String

    var body: some View {
        HStack(spacing: 7) {
            Text(value).font(.subheadline.weight(.medium))
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).accessibilityHidden(true)
        }
        .foregroundStyle(MolaTheme.ink)
        .modifier(MolaDirectoryButtonSurface())
    }
}

struct MolaDirectoryButtonSurface: ViewModifier {
    var selected = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        content
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .frame(minWidth: 44, minHeight: 44)
            .background(selected ? MolaTheme.pale : MolaTheme.surface, in: shape)
            .overlay { shape.strokeBorder(selected ? MolaTheme.brand : MolaTheme.line).allowsHitTesting(false) }
            .contentShape(Rectangle())
    }
}

struct MolaDirectoryFilterButton: View {
    let active: Int
    var iconOnly = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease").accessibilityHidden(true)
                if !iconOnly { Text(active > 0 ? "筛选 \(active)" : "筛选") }
                else if active > 0 { Text("\(active)") }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(active > 0 ? MolaTheme.brand : MolaTheme.ink)
            .fixedSize(horizontal: true, vertical: false)
            .modifier(MolaDirectoryButtonSurface(selected: active > 0))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("筛选")
        .accessibilityValue(active > 0 ? "已选择 \(active) 项" : "全部")
    }
}

struct MolaDirectoryBar<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder let content: () -> Content

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
        layout { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Keep outlines inside the inset-grouped list's rounded clipping region.
            .padding(4)
    }
}

struct MolaDirectorySearchBar<Controls: View>: View {
    let prompt: String
    let identifier: String
    @Binding var text: String
    @Binding var editing: Bool
    @ViewBuilder let controls: () -> Controls
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        MolaDirectoryBar {
            if !editing { controls() }
            MolaDirectorySearchField(editing ? prompt : "搜索", text: $text, editing: $editing, identifier: identifier)
                .accessibilityLabel(prompt)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: editing)
        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
    }
}

struct MolaDirectorySearchNavigation: ViewModifier {
    let editing: Bool
    let title: String
    let identifier: String
    let finish: () -> Void

    func body(content: Content) -> some View {
        content
            .contentMargins(.top, editing ? 6 : nil, for: .scrollContent)
            .toolbar {
                if editing {
                    ToolbarItem(placement: .principal) {
                        Text(title).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成", action: finish).accessibilityIdentifier(identifier)
                    }
                }
            }
    }
}

struct MolaDirectoryFilterSheet<Fields: View>: View {
    let title: String
    let resultTitle: String
    let section: MolaSection
    let active: Bool
    let clear: () -> Void
    var clearIdentifier = "catalog.filters.clear"
    var compactDetent: PresentationDetent = .medium
    @ViewBuilder let fields: () -> Fields
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 9, content: fields)
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .frame(maxWidth: 580)
                    .frame(maxWidth: .infinity)
            }
            .background(MolaTheme.paper)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("清除", action: clear).disabled(!active).accessibilityLabel("清除筛选")
                        .accessibilityIdentifier(clearIdentifier)
                }
            }
            .safeAreaInset(edge: .bottom) {
                MolaButton(resultTitle) { dismiss() }
                    .frame(maxWidth: 544).padding(.horizontal, 18).padding(.vertical, 7)
                    .frame(maxWidth: .infinity).background(MolaTheme.paper)
            }
        }
        .environment(\.molaSection, section)
        .presentationDetents(typeSize >= .xxLarge ? [.large] : [compactDetent, .large])
        .presentationDragIndicator(.visible)
    }
}
