import SwiftUI

struct TestSubmissionConfirmation: View {
    let message: String
    let submit: () -> Void
    let resume: () -> Void

    var body: some View {
        MolaCard(tint: MolaTheme.peach) {
            Label("提交试卷", systemImage: "checkmark.seal").font(.headline)
            Text(message)
                .font(.subheadline)
            MolaButton("确认提交", action: submit)
                .accessibilityIdentifier("test.confirmSubmit")
            Button("返回作答", action: resume)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(MolaTheme.link)
                .frame(maxWidth: .infinity, minHeight: 44)
                .buttonStyle(.plain)
        }
    }
}
