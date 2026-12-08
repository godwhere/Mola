import SwiftUI

struct StudyPreferencesView: View {
    let store: StudyStore
    @AppStorage(MolaTextSize.preferenceKey) private var textSize = MolaTextSize.system
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var issue: String?
    @State private var showsVocabularySettings = false

    var body: some View {
        MolaScreen(title: "学习偏好", section: .profile) {
            MolaCard {
                Label("字体大小", systemImage: "textformat.size")
                    .font(.headline).accessibilityAddTraits(.isHeader)
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading) {
                        ForEach(MolaTextSize.allCases) { option in
                            Button {
                                textSize = option
                            } label: {
                                HStack {
                                    Text(option.title)
                                    Spacer()
                                    if option == textSize { Image(systemName: "checkmark") }
                                }.frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(option == textSize ? .isSelected : [])
                        }
                    }
                } else {
                    Picker("字体大小", selection: $textSize) {
                        ForEach(MolaTextSize.allCases) { option in Text(option.title).tag(option) }
                    }
                    .pickerStyle(.segmented)
                    .frame(minHeight: 44)
                }
                Text("例句　A change of pace.")
                    .font(.body)
                    .accessibilityIdentifier("preferences.textSize.preview")
            }
            MolaCard {
                Text("启动页面").font(.headline)
                ForEach([StudyTab.learn, .professional], id: \.self) { tab in
                    Button {
                        do {
                            try store.update { $0.profile.preferredTab = tab }
                            issue = nil
                        } catch { issue = error.localizedDescription }
                    } label: {
                        HStack {
                            Label(tab.title, systemImage: tab.icon)
                            Spacer()
                            if store.state.profile.preferredTab == tab {
                                Image(systemName: "checkmark").accessibilityHidden(true)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(store.state.profile.preferredTab == tab ? .isSelected : [])
                    .buttonStyle(.plain)
                }
            }
            Button {
                showsVocabularySettings = true
            } label: {
                MolaRow("词书与离线发音", icon: "speaker.wave.2")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("preferences.vocabulary")
            LearningInlineIssue(error: issue)
        }
        .sheet(isPresented: $showsVocabularySettings) {
            VocabularySettingsView(store: store)
        }
    }
}
