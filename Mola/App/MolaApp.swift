import SwiftUI
import UIKit

@main
struct MolaApp: App {
    @UIApplicationDelegateAdaptor(VocabularyDownloadAppDelegate.self) private var downloadDelegate

    var body: some Scene {
        WindowGroup {
            AppRoot()
                .modifier(MolaTextSizeModifier())
                .defaultAppStorage(AppServices.uiTestSession.flatMap { UserDefaults(suiteName: "mola.ui-test." + $0.uuidString) } ?? .standard)
        }
    }
}

private final class VocabularyDownloadAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        if VocabularyRemoteDownloads.current?.receiveBackgroundEvents(identifier: identifier,
                                                                      completion: completionHandler) != true {
            completionHandler()
        }
    }
}

private struct AppRoot: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var store: StudyStore?
    @State private var managed = ManagedConfiguration.current.map { ManagedWorkspace(configuration: $0) }
    @State private var startupFailed = false
    @State private var deadlineIssue: String?

    var body: some View {
        Group {
            if let personal = store {
                let store = managed?.selectedStore ?? personal
                Group {
                    if store.isMigrationRecovery {
                        NavigationStack { PersonalRecoveryView(personal: personal, workplace: managed) }
                    } else {
                        WorkspaceView(store: store, personal: personal)
                    }
                }
                    .environment(\.managedWorkspace, managed)
                    .id("\(store.state.profile.id.uuidString)/\(store.replacementCount)")
                    .task(id: store.replacementCount) {
                        checkDeadlines(in: store, recovering: true)
                    }
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if let message = store.storageIssue ?? deadlineIssue {
                            VStack(spacing: 5) {
                                Text(message)
                                Button("重试保存") {
                                    recover(store)
                                    checkDeadlines(in: store)
                                }
                                .fontWeight(.semibold)
                            }
                            .font(.footnote)
                            .foregroundStyle(MolaTheme.warning)
                            .padding(8)
                            .frame(maxWidth: .infinity)
                            .background(MolaTheme.peach)
                        }
                    }
            } else {
                ArchiveOpeningView(failed: startupFailed, retry: load)
            }
        }
        .tint(MolaTheme.link)
        // Notification cleanup is best-effort and must not block the first frame
        // while the simulator or system notification service is warming up.
        .task(priority: .utility) {
            Task.detached(priority: .utility) { StudyReminders.cancelLegacyNotifications() }
        }
        .task {
            if store == nil, !startupFailed { load() }
        }
        .task { await VocabularyRemoteDownloads.current?.restore() }
        .task(id: scenePhase) {
            guard scenePhase == .active, let managed else { return }
            if store == nil, !startupFailed { load() }
            await managed.open(personal: store)
            while !Task.isCancelled {
                await managed.checkAccountArchive()
                managed.requestSync()
                await managed.resumeCommerceDelivery()
                do { try await Task.sleep(for: .seconds(25)) } catch { return }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, let store = managed?.selectedStore ?? store else { return }
            checkDeadlines(in: store)
        }
    }

    private func checkDeadlines(in store: StudyStore, recovering: Bool = false) {
        guard !store.isMigrationRecovery else { return }
        do {
            try WritingUseCases.submitExpired(in: store)
            _ = try ReadingUseCases.submitIfDue(in: store)
            try ListeningSubmission.settle(in: store, recoveringInterruptedPlayback: recovering)
            deadlineIssue = nil
        } catch {
            deadlineIssue = "一份到期作答尚未保存。"
        }
    }

    private func load() {
        do {
            store = try AppServices.makeStudyStore()
            startupFailed = false
        } catch {
            startupFailed = true
        }
    }

    private func recover(_ store: StudyStore) {
        do {
            try store.recoverIfNecessary()
        } catch {
            // The existing recovery message remains on screen while the journal is retained.
        }
    }
}

struct ArchiveOpeningView: View {
    let failed: Bool
    let retry: () -> Void

    var body: some View {
        if failed {
            MolaScreen(title: "学习档案暂时打不开", section: .profile) {
                MolaCard(tint: MolaTheme.peach) {
                    Text("原始档案已保留。请在设备解锁后重新尝试。")
                }
                MolaButton("重试", icon: "arrow.clockwise", action: retry)
            }
        } else {
            VStack(spacing: 16) {
                MolaBrandSymbol(size: 58)
                ProgressView("正在打开学习档案").tint(MolaTheme.brand)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .molaPageBackground()
        }
    }
}

private struct WorkspaceView: View {
    let store: StudyStore
    let personal: StudyStore
    @State private var tab: StudyTab

    init(store: StudyStore, personal: StudyStore) {
        self.store = store
        self.personal = personal
        _tab = State(initialValue: store.state.profile.preferredTab)
    }

    var body: some View {
        if store.state.profile.isConfigured {
            tabContent
        } else {
            OnboardingView(store: store) { selected in
                tab = selected
            }
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        if #available(iOS 18.0, *) {
            TabView(selection: $tab) {
                ForEach(StudyTab.allCases, id: \.self) { item in
                    Tab(item.title, systemImage: item.icon, value: item) {
                        destination(item)
                    }
                    .accessibilityIdentifier("tab.\(item.rawValue)")
                }
            }
        } else {
            TabView(selection: $tab) {
                ForEach(StudyTab.allCases, id: \.self) { item in
                    destination(item)
                        .tabItem {
                            Label(item.title, systemImage: item.icon)
                                .accessibilityIdentifier("tab.\(item.rawValue)")
                        }
                        .tag(item)
                }
            }
        }
    }

    @ViewBuilder
    private func destination(_ item: StudyTab) -> some View {
        switch item {
        case .learn:
            NavigationStack { FoundationLearningHome(store: store) }
        case .professional:
            NavigationStack { SpecialtyTestsHome(store: store) }
        case .daily:
            DailyHome(store: store)
        case .profile:
            NavigationStack { StudyProfileView(store: store, personal: personal) }
        }
    }
}
