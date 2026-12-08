import SwiftUI

struct WritingSession: View {
    let store: StudyStore
    let id: UUID

    var body: some View {
        if store.state.writing.attempts.contains(where: { $0.id == id }) {
            WritingResultView(store: store, attemptID: id)
        } else if let draft = store.state.writing.drafts.first(where: { $0.id == id }) {
            WritingEditor(store: store, draft: draft)
                .id(id)
        } else {
            MolaScreen(title: "写作工作区", section: .writing) {
                LearningEmptyCard(title: "找不到稿件", message: "可从写作测试重新选择题目。")
            }
        }
    }
}

private struct WritingEditor: View {
    private enum Field: Hashable { case essay, outline }

    let store: StudyStore
    let draft: WritingDraft

    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var focused: Field?
    @State private var selected = Field.essay
    @State private var input: WritingInput
    @State private var editedAt: Date
    @State private var remaining: TimeInterval?
    @State private var issue: String?
    @State private var confirming = false
    @State private var saveStatus = "草稿已保存"
    private let replacementCount: Int

    init(store: StudyStore, draft: WritingDraft) {
        self.store = store
        self.draft = draft
        self.replacementCount = store.replacementCount
        _input = State(initialValue: draft.input)
        _editedAt = State(initialValue: draft.changedAt)
        _remaining = State(initialValue: draft.remaining(at: .now))
    }

    var body: some View {
        MolaScreen(title: draft.isRevision ? "写作修订" : "写作作答", subtitle: draft.task.title, section: .writing) {
            HStack(alignment: .firstTextBaseline) {
                Label("\(WritingInput.wordCount(input.essay)) 词", systemImage: "textformat")
                    .accessibilityIdentifier("writing.words")
                Spacer(minLength: 6)
                if let remaining {
                    Label(clockText(remaining), systemImage: "timer")
                        .monospacedDigit()
                        .foregroundStyle(remaining < 60 ? MolaTheme.error : MolaTheme.link)
                        .accessibilityLabel("剩余 \(Int(remaining.rounded(.up))) 秒")
                } else {
                    Text("不限时修订").foregroundStyle(MolaTheme.muted)
                }
            }
            .font(.subheadline.weight(.semibold))
            DisclosureGroup {
                WritingQuestionCard(task: draft.task)
            } label: {
                Text("查看题目").font(.headline)
            }
            .foregroundStyle(MolaTheme.ink)

            Picker("写作区域", selection: $selected) {
                Text("作文正文").tag(Field.essay)
                Text("提纲").tag(Field.outline)
            }
            .pickerStyle(.segmented)
            .onChange(of: selected) { _, _ in focused = nil }

            editor
            Text(saveStatus)
                .font(.footnote)
                .foregroundStyle(MolaTheme.muted)
                .accessibilityIdentifier("writing.saveStatus")
            LearningInlineIssue(error: issue)
            if draft.isRevision {
                WritingModelEssayCard(store: store, task: draft.task, title: "对照参考范文")
            }
            if confirming, remaining != 0 {
                TestSubmissionConfirmation(
                    message: "这版稿件将保存在学习记录，可另写修订稿。",
                    submit: { submit() }, resume: { confirming = false }
                )
            } else {
                MolaButton(remaining == 0 ? "保存到时作答" : draft.isRevision ? "保存修订稿" : "提交本次作文") {
                    focused = nil
                    if remaining == 0 { submit(monotonicExpired: true) }
                    else { confirming = true }
                }
                .disabled(!input.hasEssay && remaining != 0)
                .accessibilityIdentifier("writing.submit")
            }
        }
        .task(id: input) {
            guard input != current?.input else { return }
            do {
                try await Task.sleep(for: .milliseconds(320))
                flush()
            } catch is CancellationError {
                // The latest edit schedules the next save.
            } catch { issue = error.localizedDescription }
        }
        .task(id: draft.id) { await trackDeadline() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { flush() }
            if phase == .active, current?.remaining(at: .now) == 0 { submit() }
        }
        .onDisappear { flush() }
    }

    private var editor: some View {
        let keyPath: WritableKeyPath<WritingInput, String> = selected == .essay ? \.essay : \.outline
        let text = Binding {
            input[keyPath: keyPath]
        } set: { value in
            guard remaining != 0 else { return }
            var next = input
            next[keyPath: keyPath] = value
            guard next.isValid else {
                issue = WritingIssue.tooLong.localizedDescription
                return
            }
            input = next
            editedAt = .now
            saveStatus = "正在保存草稿"
        }
        return TextEditor(text: text)
            .font(.body)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .scrollContentBackground(.hidden)
            .frame(minHeight: selected == .essay ? 210 : 155)
            .padding(8)
            .background(MolaTheme.surface, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(MolaTheme.line).allowsHitTesting(false))
            .focused($focused, equals: selected)
            .disabled(remaining == 0)
            .accessibilityLabel(selected == .essay ? "作文正文" : "写作提纲")
            .accessibilityIdentifier(selected == .essay ? "writing.essay" : "writing.outline")
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("收起键盘") { focused = nil }
                }
            }
    }

    private var current: WritingDraft? {
        guard replacementCount == store.replacementCount else { return nil }
        return store.state.writing.drafts.first { $0.id == draft.id }
    }

    private func flush() {
        guard let current, current.input != input else { return }
        do {
            try WritingUseCases.save(input, id: draft.id, editedAt: editedAt, in: store)
            saveStatus = "草稿已保存"
            issue = nil
        } catch {
            saveStatus = "本次更改尚未保存"
            issue = error.localizedDescription
        }
    }

    private func submit(monotonicExpired: Bool = false) {
        guard current != nil else { return }
        do {
            try WritingUseCases.submit(
                id: draft.id, in: store, latestInput: input,
                editedAt: editedAt, monotonicExpired: monotonicExpired
            )
        } catch { issue = error.localizedDescription }
    }

    private func trackDeadline() async {
        guard let start = current?.remaining(at: .now) else { return }
        let clock = ContinuousClock()
        let end = clock.now.advanced(by: .seconds(start))
        while !Task.isCancelled, let value = current?.remaining(at: .now) {
            let interval = clock.now.duration(to: end).components
            let monotonicRemaining = Double(interval.seconds) + Double(interval.attoseconds) / 1e18
            let left = max(0, min(value, monotonicRemaining))
            remaining = left
            if left == 0 {
                focused = nil
                submit(monotonicExpired: true)
                return
            }
            do { try await Task.sleep(for: .milliseconds(400)) }
            catch { return }
        }
    }

    private func clockText(_ duration: TimeInterval) -> String {
        let seconds = Int(duration.rounded(.up))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}
