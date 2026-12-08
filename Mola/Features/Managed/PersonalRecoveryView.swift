import SwiftUI

struct PersonalRecoveryView: View {
    let personal: StudyStore
    let workplace: ManagedWorkspace?

    @State private var export: MolaBackupExport?
    @State private var showingExport = false
    @State private var confirmingNewArchive = false
    @State private var busy = false
    @State private var issue: String?

    var body: some View {
        MolaScreen(title: "本机档案恢复副本", subtitle: subtitle, section: .account) {
            if let workplace {
                if let intent = personal.state.personalMigration, let binding = workplace.binding,
                   binding.accountID == intent.accountID, workplace.configuration.baseURL == intent.origin {
                    if attached {
                        MolaButton("使用云账号档案", icon: "person.crop.rectangle") { workplace.selectCloud(true) }
                            .accessibilityIdentifier("managed.selectArchive")
                    } else {
                        MolaButton("接续迁移", icon: "arrow.clockwise") {
                            Task { await workplace.open(personal: personal) }
                        }
                        .disabled(workplace.working)
                    }
                }
                NavigationLink {
                    ManagedAccountView(workplace: workplace, personal: personal)
                } label: {
                    MolaRow("账号与云服务", icon: "person.crop.circle")
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("profile.managed")
            }
            MolaSecondaryButton("导出恢复副本", icon: "square.and.arrow.up") { Task { await prepareExport() } }
                .disabled(busy)
            if attached {
                MolaSecondaryButton("新建本机档案", icon: "plus") { confirmingNewArchive = true }
                    .accessibilityIdentifier("managed.newPersonalArchive")
                    .disabled(busy)
            }
            if busy { ProgressView("正在保存恢复副本") }
            LearningInlineIssue(error: issue ?? workplace?.issue)
        }
        .fileExporter(isPresented: $showingExport, item: export, contentTypes: [.molaBackup],
                      defaultFilename: "雅思魔啦迁移恢复副本", onCompletion: { result in
            if case let .failure(error) = result { issue = error.localizedDescription }
            discardExport()
        }, onCancellation: discardExport)
        .confirmationDialog("新建本机档案？", isPresented: $confirmingNewArchive, titleVisibility: .visible) {
            Button("保存副本并新建") { Task { await createArchive() } }
            Button("返回", role: .cancel) {}
        } message: {
            Text("原档案将保存到「备份与恢复」，可随时导出。新本机档案从空白开始。")
        }
    }

    private var attached: Bool { personal.state.personalMigration?.phase == .attached }

    private var subtitle: String {
        attached ? "迁移已确认。这里保留本机恢复副本。" : "云端已提交，正在把本机修改接入原批次。"
    }

    private func prepareExport() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            export = try await ResourceUseCases.createBackup(from: personal, includeRecordings: true)
            showingExport = true
            issue = nil
        } catch { issue = error.localizedDescription }
    }

    private func createArchive() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do { try await ManagedMigration.createIndependentProfile(in: personal) }
        catch { issue = error.localizedDescription }
    }

    private func discardExport() {
        export?.discard()
        export = nil
    }
}
