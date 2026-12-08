import SwiftUI
import UniformTypeIdentifiers

struct ManagedAccountDataView: View {
    let workplace: ManagedWorkspace
    let store: StudyStore
    let personal: StudyStore

    @State private var document: ManagedAccountExport?
    @State private var presentingExport = false
    @State private var confirmClear = false
    @State private var confirmDeletion = false
    @State private var issue: String?
    @State private var notice: String?
    @State private var busy = false

    var body: some View {
        MolaScreen(title: "云端数据与账号注销", section: .account) {
            MolaCard {
                Label("当前账号数据", systemImage: "lock.shield").font(.headline)
                Text("导出包含云端学习记录、原件清单和已完成的托管 AI 反馈。媒体原件可单独下载。")
                    .font(.subheadline).foregroundStyle(MolaTheme.muted)
                MolaSecondaryButton("导出云端记录", icon: "square.and.arrow.up") { Task { await export() } }
                    .accessibilityIdentifier("managed.export")
                if workplace.capabilities?.media == true {
                    NavigationLink {
                        ManagedMediaView(workplace: workplace, store: store)
                    } label: {
                        MolaRow("下载或删除云端原件", icon: "folder")
                    }.buttonStyle(.plain)
                    MolaSecondaryButton("清除本机云端下载") { confirmClear = true }
                }
                if workplace.capabilities?.cloudRecordRemoval == true, let binding = workplace.binding,
                   binding.accountID == store.managedAccountID {
                    NavigationLink {
                        ManagedCloudRecordsView(workplace: workplace, binding: binding)
                    } label: {
                        MolaRow("删除一项云端记录", icon: "trash")
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("managed.cloudRecords")
                }
            }
            deletion
            if busy { ProgressView("正在处理") }
            if let notice { Text(notice).font(.footnote).foregroundStyle(MolaTheme.link) }
            LearningInlineIssue(error: issue ?? workplace.issue)
        }
        .fileExporter(isPresented: $presentingExport, document: document, contentType: .json,
                      defaultFilename: "雅思魔啦云端学习记录.json") { result in
            defer { document = nil }
            do {
                _ = try result.get()
                notice = document?.includesAssessmentReports == false
                    ? "已导出当前服务提供的云端学习记录和原件清单。"
                    : "云端学习数据已导出。"
            } catch { issue = error.localizedDescription }
        }
        .confirmationDialog("清除本机云媒体下载？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清除本机下载", role: .destructive) {
                do {
                    try ManagedMedia.clearDownloads(in: store)
                    notice = "本机云媒体下载已清除。"
                } catch { issue = error.localizedDescription }
            }
            Button("返回", role: .cancel) {}
        } message: { Text("云端原件可再次下载。") }
        .confirmationDialog("确定注销雅思魔啦账号？", isPresented: $confirmDeletion, titleVisibility: .visible) {
            Button("确认注销", role: .destructive) { Task { await removeAccount() } }
            Button("返回", role: .cancel) {}
        } message: {
            Text("服务会撤销账号会话，并清理云端学习记录、原件及该账号在本机的档案。请先导出需保留的内容。Apple 的自动续订需在系统订阅中管理。")
        }
    }

    private var deletion: some View {
        MolaCard(tint: MolaTheme.peach) {
            Label("注销账号", systemImage: "person.crop.circle.badge.minus").font(.headline)
            Text("注销会停止同步与托管任务。Apple 订阅的自动续订需在系统中管理。")
                .font(.subheadline)
            if workplace.commerce != nil,
               let url = URL(string: "https://apps.apple.com/account/subscriptions") {
                Link("管理 Apple 订阅", destination: url)
                    .font(.subheadline).frame(minHeight: 44)
            }
            if workplace.deletionPending {
                Text("需要重新核对上次注销请求。") .font(.footnote)
                MolaSecondaryButton("继续核对注销") { Task { await removeAccount() } }
            } else if workplace.authenticatedAt.map({ Date.now.timeIntervalSince($0) < 540 }) == true {
                Text("身份已验证。").font(.footnote)
                Button("注销当前账号", role: .destructive) { confirmDeletion = true }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("managed.deleteAccount")
            } else {
                Text("操作前请重新验证当前账号。").font(.footnote)
                if workplace.capabilities?.appleSignIn == true {
                    ManagedAppleSignInButton(workplace: workplace, purpose: .reauthenticate)
                }
                if workplace.hasLocalSignIn {
                    ManagedLocalSignInForm(workplace: workplace, reauthenticate: true)
                }
            }
        }
        .disabled(busy || workplace.working)
    }

    private func export() async {
        guard !busy, let client = workplace.accountClient else { return }
        busy = true
        defer { busy = false }
        do {
            let snapshot = try await ManagedSyncCoordinator.exportAccount(client: client)
            guard workplace.binding == client.binding else { throw ManagedError.changed }
            document = try ManagedAccountExport(snapshot: snapshot)
            issue = nil
            presentingExport = true
        } catch { issue = error.localizedDescription }
    }

    private func removeAccount() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await workplace.deleteAccount(personal: personal)
            issue = nil
        } catch { issue = error.localizedDescription }
    }
}

struct ManagedDeletionReceiptView: View {
    let workplace: ManagedWorkspace
    let receipt: String
    @State private var progress: ManagedDeletionProgress?
    @State private var issue: String?

    var body: some View {
        MolaScreen(title: "账号注销进度", section: .account) {
            MolaCard {
                Label(progress?.status == "completed" ? "云端学习数据已清除" : "注销已受理",
                      systemImage: "checkmark.shield").font(.headline)
                if progress?.appleRevocationPending == true {
                    Text("Apple 授权撤销仍在处理中。").font(.footnote)
                }
                DisclosureGroup("查看删除回执") {
                    Text(receipt).font(.caption2).textSelection(.enabled)
                }
            }
            MolaSecondaryButton("刷新进度") { Task { await load() } }
            LearningInlineIssue(error: issue)
        }
        .task {
            await load()
            while !Task.isCancelled, progress?.status == "deleting" || progress?.appleRevocationPending == true {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                await load()
                if issue != nil { return }
            }
        }
    }

    private func load() async {
        do {
            progress = try await workplace.anonymous.request("/v1/account-deletions/\(receipt)")
            issue = nil
        } catch { issue = error.localizedDescription }
    }
}

struct ManagedCloudRecordsView: View {
    let workplace: ManagedWorkspace
    let binding: ManagedAccountBinding

    @State private var records: [ManagedCloudRecord] = []
    @State private var nextCursor: String?
    @State private var selected: ManagedCloudRecord?
    @State private var loaded = false
    @State private var loading = false
    @State private var deleting = false
    @State private var issue: String?
    @State private var notice: String?

    private var activeClient: ManagedClient? {
        guard let client = workplace.accountClient, client.binding == binding else { return nil }
        return client
    }

    var body: some View {
        if workplace.binding == binding {
            list
        } else {
            MolaScreen(title: "删除一项云端记录", section: .account) {
                LearningInlineIssue(error: ManagedError.changed.localizedDescription)
            }
        }
    }

    private var list: some View {
        MolaScreen(title: "删除一项云端记录", section: .account) {
            if loading { ProgressView("正在读取云端记录") }
            if deleting { ProgressView("正在删除") }
            if loaded && records.isEmpty && nextCursor == nil {
                LearningEmptyCard(title: "暂无可删除记录", message: "云端学习项目会显示在这里。")
            }
            if let notice { Text(notice).font(.footnote).foregroundStyle(MolaTheme.link) }
            ForEach(records, id: \.key) { record in
                MolaCard {
                    Text(title(record)).font(.subheadline.weight(.semibold))
                    HStack {
                        if let date = record.createdAt { Text(date, format: .dateTime.month().day().hour().minute()) }
                        Text(String(record.entityID.uuidString.prefix(8)))
                    }
                    .font(.caption)
                    .foregroundStyle(MolaTheme.muted)
                    Button("删除", role: .destructive) { selected = record }
                        .frame(minHeight: 44)
                        .disabled(deleting || loading)
                        .accessibilityIdentifier("managed.cloudRecordDelete.\(record.entityType).\(record.entityID.uuidString.lowercased())")
                }
            }
            if nextCursor != nil {
                MolaSecondaryButton("加载更多") { Task { await load(reload: false) } }
                    .disabled(loading || deleting)
            }
            if issue != nil && !loading && !deleting {
                MolaSecondaryButton("刷新云端记录") { Task { await load(reload: true) } }
            }
            LearningInlineIssue(error: issue ?? workplace.issue)
        }
        .task { if !loaded { await load(reload: true) } }
        .refreshable { await load(reload: true) }
        .alert("删除这项云端记录？", isPresented: Binding(get: { selected != nil }, set: {
            if !$0 { selected = nil }
        }), presenting: selected) { record in
            Button("确认删除", role: .destructive) {
                Task { await remove(record) }
            }
            Button("取消", role: .cancel) {}
        } message: { record in
            Text("将移除「\(title(record))」及其关联的云端原件与托管反馈。启用同步的设备会收到删除记录。")
        }
    }

    private func title(_ record: ManagedCloudRecord) -> String {
        if let title = record.title { return title }
        if let kind = record.taskKind { return kind == .writing ? "写作托管资料" : "口语托管资料" }
        switch record.entityType {
        case "writingDraft": return "写作草稿"
        case "attempt": return "作答记录"
        case "resource": return "私人材料"
        case "studyRevision", "studyAnnotation": return "复盘与修订"
        case "reviewCard", "reviewLog", "expression": return "收藏或历史复习记录"
        default: return "学习进度"
        }
    }

    private func load(reload: Bool) async {
        guard !loading, !deleting, let client = activeClient else { return }
        loading = true
        defer { loading = false }
        let path = "/v1/me/cloud-records"
        let cursor = reload ? nil : nextCursor
        do {
            let page: ManagedCloudRecordsPage = try await client.request(cursor.map { "\(path)?cursor=\($0)" } ?? path)
            guard workplace.binding == binding else { return }
            guard page.nextCursor == nil || page.nextCursor != cursor else {
                throw ManagedError(status: nil, code: "UNSUPPORTED_RESPONSE")
            }
            if reload { records = page.records }
            else { records.append(contentsOf: page.records) }
            nextCursor = page.nextCursor
            loaded = true
            issue = nil
        } catch is CancellationError {
        } catch { issue = error.localizedDescription }
    }

    private func remove(_ record: ManagedCloudRecord) async {
        guard !deleting, !loading, let client = activeClient else { return }
        deleting = true
        notice = nil
        defer { deleting = false }
        let id = record.entityID.uuidString.lowercased()
        do {
            let body = try JSONEncoder().encode(ManagedDeletionRequest(expectedAccountID: binding.accountID))
            _ = try await client.bytes("/v1/me/cloud-records/\(record.entityType)/\(id)", method: .delete, payload: body)
            guard workplace.binding == binding else { return }
            records.removeAll { $0.key == record.key }
            workplace.requestSync()
            issue = nil
            notice = "已移除这项云端记录。"
        } catch is CancellationError {
        } catch { issue = error.localizedDescription }
    }
}

private struct ManagedAccountExport: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let data: Data
    let includesAssessmentReports: Bool?

    init(snapshot: ManagedExportSnapshot) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        data = try encoder.encode(snapshot)
        includesAssessmentReports = snapshot.assessmentReports != nil
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw ResourceFailure.integrity }
        self.data = data
        includesAssessmentReports = nil
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { .init(regularFileWithContents: data) }
}
