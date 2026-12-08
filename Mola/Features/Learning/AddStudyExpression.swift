import SwiftUI

struct AddStudyExpression: View {
    let store: StudyStore
    var sourceTitle = "个人手动收藏"
    var sourceID: UUID?
    var onSaved: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var note = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            MolaScreen(title: "收藏新表达", subtitle: sourceID == nil ? nil : sourceTitle, section: .collection) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("表达").font(.headline)
                    TextField("输入词组或句子", text: $text, axis: .vertical)
                        .lineLimit(2...4)
                        .textInputAutocapitalization(.never)
                        .padding(12).background(MolaTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("释义或语境").font(.headline)
                    TextField("可留空", text: $note, axis: .vertical)
                        .lineLimit(2...4)
                        .padding(12).background(MolaTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                }
                MolaButton("保存表达") {
                    do {
                        try saveStudyExpression(in: store, text: text, note: note, sourceTitle: sourceTitle, sourceActivityID: sourceID)
                        onSaved()
                        dismiss()
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                LearningInlineIssue(error: error)
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}
