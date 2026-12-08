import SwiftUI

private extension StudyActivity {
    var historyCategory: Context {
        switch (scope, kind) {
        case (.learning, .vocabulary), (.learning, .grammar): .foundation
        default: scope
        }
    }
}

struct StudyProfileView: View {
    @Environment(\.managedWorkspace) private var managed
    let store: StudyStore
    let personal: StudyStore

    var body: some View {
        let profile = store.state.profile
        let calendar = profile.schedule(at: .now).calendar
        let days = Set(store.state.activity.map { calendar.startOfDay(for: $0.date) }).count
        let testCount = store.state.activity.filter { $0.scope == .test }.count
        let foundationCount = store.state.activity.filter { $0.historyCategory == .foundation }.count
        let shortPracticeCount = store.state.activity.filter { $0.historyCategory == .learning }.count

        MolaListScreen(title: "我的", section: .profile, cover: "ProfileCover",
                       subtitle: store.managedAccountID == nil ? "本机学习档案" : "云账号学习档案", isRoot: true) {
            Section {
                NavigationLink {
                    FavoritesHome(store: store)
                } label: {
                    MolaRow("收藏", icon: "bookmark", showsChevron: false, section: .collection)
                }
                .accessibilityIdentifier("profile.favorites")
            }
            Section("学习记录") {
                HStack(spacing: 8) {
                    MolaMetric(value: String(foundationCount + shortPracticeCount), title: "学习练习")
                    MolaMetric(value: String(testCount), title: "专项测试")
                    MolaMetric(value: String(days), title: "活跃天数")
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                NavigationLink {
                    StudyHistoryView(store: store)
                } label: {
                    MolaRow("查看学习记录", icon: "clock", showsChevron: false)
                }
                .accessibilityIdentifier("profile.history")
            }

            Section {
                NavigationLink {
                    DataManagementView(store: store)
                } label: {
                    MolaRow("内容与个人数据", subtitle: "材料、备份和离线存储", icon: "folder", showsChevron: false)
                }
                .accessibilityIdentifier("profile.data")
                NavigationLink {
                    LearningSourcesView()
                } label: {
                    MolaRow("学习内容与来源", subtitle: "词库、题量和内容许可", icon: "books.vertical", showsChevron: false)
                }
                .accessibilityIdentifier("profile.sources")
                if let managed {
                    NavigationLink {
                        ManagedAccountView(workplace: managed, personal: personal)
                    } label: {
                        MolaRow("账号与云服务", subtitle: "登录、同步与托管服务", icon: "person.crop.circle", showsChevron: false)
                    }
                    .accessibilityIdentifier("profile.managed")
                }
            } header: {
                Text("内容与数据")
            } footer: {
                Text(store.managedAccountID == nil ? "学习记录默认保存在这台设备。" : "同步范围可在账号与云服务中调整。")
            }
            Section("学习设置") {
                NavigationLink {
                    StudyPreferencesView(store: store)
                } label: {
                    MolaRow("学习偏好", subtitle: "字体大小、启动页面", icon: "slider.horizontal.3", showsChevron: false)
                }
                .accessibilityIdentifier("profile.preferences")
                NavigationLink {
                    AISettingsView(store: store)
                } label: {
                    MolaRow("AI 接入与使用控制", subtitle: "配置个人服务与反馈范围", icon: "sparkles", showsChevron: false)
                }
            }
        }
    }
}

struct StudyHistoryView: View {
    private enum Range: String, CaseIterable {
        case week = "本周"
        case month = "本月"
        case all = "全部"

        func contains(_ date: Date, now: Date, calendar: Calendar) -> Bool {
            let component: Calendar.Component
            switch self {
            case .week: component = .weekOfYear
            case .month: component = .month
            case .all: return true
            }
            return calendar.isDate(date, equalTo: now, toGranularity: component)
        }
    }

    let store: StudyStore
    @State private var range: Range = .week
    @State private var scope: StudyActivity.Context?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let now = Date.now
        let calendar = store.state.profile.schedule(at: now).calendar
        let entries = store.state.activity
            .filter { range.contains($0.date, now: now, calendar: calendar) && (scope == nil || $0.historyCategory == scope) }
            .sorted { $0.date > $1.date }

        MolaScreen(title: "学习记录", section: .profile) {
            MolaDirectoryBar {
                Group {
                    if typeSize.isAccessibilitySize {
                        MolaCompactPicker("时间范围", value: range.rawValue, selection: $range) { ranges }
                    } else {
                        Picker("时间范围", selection: $range) { ranges }.pickerStyle(.segmented)
                    }
                }
                .accessibilityIdentifier("history.range")
                .frame(maxWidth: .infinity, alignment: .leading)
                MolaCompactPicker("记录类型", value: scope?.title ?? "全部记录", selection: $scope) {
                    Text("全部记录").tag(Optional<StudyActivity.Context>.none)
                    ForEach(StudyActivity.Context.allCases, id: \.self) { value in Text(value.title).tag(Optional(value)) }
                }
                .accessibilityIdentifier("history.type")
            }
            HStack(spacing: 8) {
                MolaMetric(value: String(entries.filter { $0.scope != .test && $0.scope != .review }.count), title: "学习")
                MolaMetric(value: String(entries.filter { $0.scope == .test }.count), title: "测试")
                MolaMetric(value: String(entries.filter { $0.scope == .review }.count), title: "复盘")
            }
            if entries.isEmpty {
                MolaCard(tint: MolaTheme.pale) {
                    Label("这段时间还没有学习记录", systemImage: "clock")
                        .font(.headline)
                    Text("完成学习、测试或复习后，可在这里回到原始记录。")
                        .font(.subheadline)
                        .foregroundStyle(MolaTheme.muted)
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(entries) { activity in
                        NavigationLink {
                            StudyActivityDetail(store: store, activity: activity)
                        } label: {
                            MolaRow(
                                activity.title,
                                subtitle: "\(activity.historyCategory.title) · \(activity.kind.title) · \(activity.detail)\n\(activity.date.formatted(.dateTime.month().day().hour().minute()))",
                                icon: activity.kind.symbol
                            )
                        }
                        Divider().overlay(MolaTheme.line)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private var ranges: some View {
        ForEach(Range.allCases, id: \.self) { Text($0.rawValue).tag($0) }
    }
}

struct StudyActivityDetail: View {
    let store: StudyStore
    let activity: StudyActivity

    var body: some View {
        switch activity.kind {
        case .speaking:
            SpeakingActivityDetail(store: store, activity: activity)
        case .reading:
            ReadingActivityDetail(store: store, activity: activity)
        case .writing:
            WritingActivityDetail(store: store, activity: activity)
        case .vocabulary:
            VocabularyActivityDetail(store: store, activity: activity)
        case .lesson, .listening, .review, .grammar, .articleReading, .articleAloud:
            LearningActivityDetail(store: store, activity: activity)
        }
    }
}

extension StudyActivity.Kind {
    var symbol: String {
        switch self {
        case .speaking: "mic"
        case .listening: "headphones"
        case .reading: "book"
        case .writing: "pencil.line"
        case .lesson: "sparkles"
        case .vocabulary: "text.book.closed"
        case .grammar: "abc"
        case .articleReading: "doc.text"
        case .articleAloud: "waveform"
        case .review: "arrow.clockwise"
        }
    }
}
