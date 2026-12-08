import SwiftUI

struct OnboardingView: View {
    let store: StudyStore
    let didSave: (StudyTab) -> Void
    @State private var issue: String?

    var body: some View {
        MolaScreen(title: "雅思魔啦", subtitle: "欢迎使用 Mola", section: .foundation, cover: "ExamsCover") {
            MolaCard {
                MolaRow("基础学习", subtitle: "翻单词、学语法、读文章", icon: "books.vertical", showsChevron: false)
                Divider()
                MolaRow("专业测试", subtitle: "阅读、听力、写作与口语", icon: "list.clipboard", showsChevron: false, section: .professional)
                Divider()
                MolaRow("收藏", subtitle: "把想再看的内容放在一起", icon: "bookmark", showsChevron: false, section: .collection)
            }
            MolaButton("进入 Mola", icon: "arrow.right") {
                do {
                    try store.update { $0.profile.isConfigured = true }
                    didSave(store.state.profile.preferredTab)
                } catch { issue = error.localizedDescription }
            }
            .accessibilityIdentifier("onboarding.save")
            LearningInlineIssue(error: issue)
        }
    }
}
