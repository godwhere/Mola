import SwiftUI

struct ListeningWorksheet<Content: View>: View {
    let title: String
    let questions: [LearningQuestion]
    let answers: [String: LearningAnswer]
    let initialIndex: Int
    let player: ListeningAudioControls
    var showsConfirmation = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollViewReader { scroll in
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    player
                    if questions.count > 1 { questionMenu(scroll) }
                }
                .frame(maxWidth: 580)
                .padding(.horizontal, 20)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity)
                .background(MolaTheme.surface)
                .overlay(alignment: .bottom) { Divider() }

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24, content: content)
                        .frame(maxWidth: 580, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.top, 14)
                        .padding(.bottom, 28)
                        .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .onAppear {
                if initialIndex > 0, questions.indices.contains(initialIndex) {
                    scroll.scrollTo(questions[initialIndex].id, anchor: .top)
                }
            }
            .onChange(of: showsConfirmation) { _, visible in
                if visible { scroll.scrollTo("listening.confirmation", anchor: .bottom) }
            }
        }
        .environment(\.molaSection, .listening)
        .molaPageBackground()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
    }

    private func questionMenu(_ scroll: ScrollViewProxy) -> some View {
        let answered = questions.filter { answers[$0.id]?.hasContent == true }.count
        return Menu {
            ForEach(Array(questions.enumerated()), id: \.element.id) { index, question in
                let done = answers[question.id]?.hasContent == true
                Button {
                    scroll.scrollTo(question.id, anchor: .top)
                } label: {
                    Label("第 \(question.displayNumber(fallback: index + 1)) 题", systemImage: done ? "checkmark.circle.fill" : "circle")
                }
                .accessibilityValue(done ? "已答" : "未答")
                .accessibilityIdentifier("listening.jump.\(question.id)")
            }
        } label: {
            HStack(spacing: 4) {
                Text("已答 \(answered)/\(questions.count)").monospacedDigit()
                Image(systemName: "chevron.down").accessibilityHidden(true)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(MolaTheme.link)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .accessibilityLabel("定位到题目")
        .accessibilityValue("已答 \(answered) 题，共 \(questions.count) 题")
        .accessibilityIdentifier("listening.questions")
    }
}
