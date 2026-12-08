import SwiftUI

struct ManagedSyncStatusView: View {
    let workplace: ManagedWorkspace
    let personal: StudyStore
    let store: StudyStore

    @State private var selection = ManagedSyncSelection()
    @State private var plan: ManagedMigration.Plan?
    @State private var issue: String?
    @State private var busy = false
    @State private var confirmScope = false
    @State private var confirmImport = false

    var body: some View {
        MolaScreen(title: "云同步与迁移", section: .account) {
            if let archive = store.state.managedSync {
                status(archive)
                scope(archive)
                migration(archive)
                if !archive.conflicts.isEmpty || hasDraftBranches(archive) {
                    NavigationLink {
                        ManagedConflictsView(store: store, workplace: workplace)
                    } label: {
                        MolaRow("同步冲突", subtitle: "核对本机修改与云端版本", icon: "doc.on.doc")
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("managed.conflicts")
                }
            }
            if workplace.capabilities?.media == true {
                NavigationLink {
                    ManagedMediaView(workplace: workplace, store: store)
                } label: {
                    MolaRow("录音和私人资料原件", subtitle: workplace.mediaUploadIssues.isEmpty
                            ? "查看云端状态与本机下载" : "\(workplace.mediaUploadIssues.count) 份原件未能备份", icon: "waveform")
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("managed.media")
            }
            LearningInlineIssue(error: issue ?? workplace.issue)
        }
        .task {
            selection = store.state.managedSync?.selection ?? ManagedSyncSelection()
            do { plan = try ManagedMigration.plan(in: store) } catch { issue = error.localizedDescription }
        }
        .confirmationDialog("保存云同步范围？", isPresented: $confirmScope, titleVisibility: .visible) {
            Button("启用所选范围", action: enable)
            Button("返回", role: .cancel) {}
        } message: {
            Text("以下范围用于账号 \(store.state.profile.id.uuidString.prefix(8))。旧档案可单独迁移。")
        }
        .confirmationDialog("确认导入本机档案？", isPresented: $confirmImport, titleVisibility: .visible) {
            Button("上传选定记录") { Task { await uploadPlan() } }
            Button("返回", role: .cancel) {}
        } message: {
            if let plan {
                Text("导入 \(plan.itemCount) 项到账号 \(plan.expectedAccountID.uuidString.prefix(8))。迁移前备份保存在这台设备。")
            }
        }
    }

    private func status(_ archive: ManagedSyncArchive) -> some View {
        MolaCard(tint: MolaTheme.pale) {
            Label(archive.enabled ? "同步已开启" : "同步已暂停", systemImage: "arrow.triangle.2.circlepath")
                .font(.headline).accessibilityIdentifier("managed.syncState")
            LabeledContent("文字待同步", value: "\(archive.queue.count) 项")
            if workplace.capabilities?.syncWrites == false {
                Text("云端上传暂缓。待提交记录保留在本机。")
                    .font(.footnote).foregroundStyle(MolaTheme.muted)
            }
            if let last = archive.lastSyncedAt {
                LabeledContent("上次文字同步", value: last.formatted(date: .abbreviated, time: .shortened))
            }
            if workplace.syncing { ProgressView("正在同步") }
        }
        .font(.subheadline)
    }

    private func scope(_ archive: ManagedSyncArchive) -> some View {
        MolaCard {
            Text("本机上传范围").font(.headline)
            Toggle("学习记录和进度", isOn: $selection.records)
            Toggle("草稿和作答复盘", isOn: $selection.drafts)
            Toggle("收藏和历史复习记录", isOn: $selection.expressions)
            Text("学习记录包含词汇记忆、语法作答与文章自评。")
                .font(.footnote).foregroundStyle(MolaTheme.muted)
            if workplace.capabilities?.media == true {
                Toggle("口语与文章朗读录音", isOn: $selection.recordings).disabled(!selection.records)
                Toggle("私人资料及原件", isOn: $selection.privateResources)
                Text("云端支持 M4A、MP3、WAV、TXT 和 JSON。音频单个最多 32 MB。").font(.footnote)
                    .foregroundStyle(MolaTheme.muted)
            }
            MolaButton(archive.enabled ? "更新同步范围" : "开启所选范围") { confirmScope = true }
                .accessibilityIdentifier("managed.enableSync")
            if archive.enabled {
                MolaSecondaryButton("立即同步", icon: "arrow.clockwise") { workplace.requestSync() }
                    .accessibilityIdentifier("managed.syncNow")
                MolaSecondaryButton("暂停同步") {
                    do { try ManagedSyncCoordinator.pause(in: store) } catch { issue = error.localizedDescription }
                }
            } else {
                MolaSecondaryButton("拉取已有云记录", icon: "icloud.and.arrow.down") { workplace.requestSync(pull: true) }
                    .accessibilityIdentifier("managed.pull")
            }
        }
        .font(.subheadline)
        .disabled(busy || workplace.syncing)
    }

    private func migration(_ archive: ManagedSyncArchive) -> some View {
        MolaCard {
            Text("迁移本机档案").font(.headline)
            if let plan {
                LabeledContent("目标账号", value: String(plan.expectedAccountID.uuidString.prefix(8)))
                LabeledContent("快照记录", value: "\(plan.itemCount) 项")
                Text(selectionSummary(plan.selection)).font(.footnote).foregroundStyle(MolaTheme.muted)
                if FileManager.default.fileExists(atPath: ManagedMigration.recoveryURL(in: store).path) {
                    ShareLink(item: ManagedMigration.recoveryURL(in: store)) {
                        MolaActionLabel("导出迁移前备份", icon: "square.and.arrow.up")
                    }
                    .buttonStyle(MolaActionStyle())
                }
                if archive.importedMigrationID == plan.migrationID {
                    Text("档案迁移已确认。已勾选的媒体按各自状态继续处理。")
                        .font(.footnote).accessibilityIdentifier("managed.importComplete")
                } else {
                    MolaButton("确认迁移到此账号", icon: "icloud.and.arrow.up") { confirmImport = true }
                        .accessibilityIdentifier("managed.resumeImport")
                        .disabled(workplace.capabilities?.syncWrites == false && personal.state.personalMigration?.id != plan.migrationID)
                }
            } else {
                Text("先冻结选定范围并创建可恢复的原档案备份。")
                    .font(.subheadline).foregroundStyle(MolaTheme.muted)
                MolaSecondaryButton("准备迁移备份", icon: "doc.badge.plus") { Task { await preparePlan() } }
                    .accessibilityIdentifier("managed.prepareImport")
                    .disabled(workplace.usingCloud || !anyScope)
            }
            if busy { ProgressView("正在处理迁移") }
        }
        .font(.subheadline)
        .disabled(busy || workplace.syncing)
    }

    private var anyScope: Bool {
        selection.records || selection.drafts || selection.expressions || selection.privateResources
    }

    private var adjustedSelection: ManagedSyncSelection {
        var value = selection
        if !value.records { value.recordings = false }
        return value
    }

    private func hasDraftBranches(_ archive: ManagedSyncArchive) -> Bool {
        archive.baseline.values.contains { ($0.payload?["branches"]?.elements ?? []).isEmpty == false }
    }

    private func selectionSummary(_ scope: ManagedSyncSelection) -> String {
        var items: [String] = []
        if scope.records { items.append("学习记录") }
        if scope.drafts { items.append("草稿和复盘") }
        if scope.expressions { items.append("收藏与历史复习") }
        if scope.recordings { items.append("录音") }
        if scope.privateResources { items.append("私人资料与原件") }
        return items.joined(separator: "、")
    }

    private func enable() {
        guard !workplace.syncing else { return }
        do {
            try ManagedSyncCoordinator.enable(adjustedSelection, in: store)
            issue = nil
            workplace.requestSync()
        } catch { issue = error.localizedDescription }
    }

    private func preparePlan() async {
        guard !busy, workplace.binding?.accountID == store.managedAccountID else { return }
        busy = true
        defer { busy = false }
        do {
            plan = try await ManagedMigration.prepare(personal: personal, cloud: store,
                                                      origin: workplace.configuration.baseURL, selection: adjustedSelection)
            issue = nil
        } catch { issue = error.localizedDescription }
    }

    private func uploadPlan() async {
        guard !busy, let plan else { return }
        busy = true
        defer { busy = false }
        do {
            try await workplace.importProfile(plan, personal: personal)
            issue = nil
        } catch { issue = error.localizedDescription }
    }
}

struct ManagedConflictsView: View {
    let store: StudyStore
    let workplace: ManagedWorkspace
    @State private var issue: String?

    var body: some View {
        MolaScreen(title: "同步冲突", section: .account) {
            if let archive = store.state.managedSync {
                let drafts = archive.baseline.values.filter { ($0.payload?["branches"]?.elements ?? []).isEmpty == false }
                    .sorted { $0.seq > $1.seq }
                ForEach(drafts, id: \.entityID) { version in
                    ForEach(version.payload?["branches"]?.elements?.compactMap { branch in
                        branch["revisionID"]?.text.map { (id: $0, payload: branch) }
                    } ?? [], id: \.id) { branch in
                        MolaCard {
                            Label("同一草稿有两份修订", systemImage: "doc.on.doc").font(.headline)
                            comparison(label: "云端正在使用", version.payload)
                            comparison(label: "并行草稿", branch.payload)
                            MolaSecondaryButton("采用并行草稿") {
                                resolveDraft(version: version, branch: branch.payload, keepBranch: true)
                            }
                            MolaSecondaryButton("保留当前云稿") {
                                resolveDraft(version: version, branch: branch.payload, keepBranch: false)
                            }
                        }
                    }
                }
                ForEach(archive.conflicts.filter { conflict in
                    conflict.code != "DRAFT_BRANCH_RETAINED" || drafts.allSatisfy { $0.key != conflict.mutation.key }
                }) { conflict in
                    let remote = archive.baseline[conflict.mutation.key]
                    MolaCard {
                        Text(conflict.code == "ENTITY_DELETED" ? "云端已删除这条记录" : "这项改动需要核对")
                            .font(.headline)
                        comparison(label: "本机改动", conflict.mutation.payload)
                        comparison(label: "云端版本", remote?.isDeleted == false ? remote?.payload : nil)
                        if let text = excerpt(conflict.mutation.payload) {
                            ShareLink(item: text) {
                                MolaActionLabel("导出本机副本", icon: "square.and.arrow.up")
                            }.buttonStyle(MolaActionStyle())
                        }
                        MolaSecondaryButton("采用云端状态") { resolve(conflict, local: false) }
                        if remote?.isDeleted == false, conflict.code == "BASE_REVISION_CONFLICT",
                           conflict.mutation.command != .append {
                            MolaSecondaryButton("采用本机修订") { resolve(conflict, local: true) }
                        }
                    }
                }
                if archive.conflicts.isEmpty && drafts.isEmpty {
                    LearningEmptyCard(title: "暂无冲突", message: "本机与云端将继续同步。")
                }
            }
            LearningInlineIssue(error: issue ?? workplace.issue)
        }
        .disabled(workplace.syncing)
    }

    private func comparison(label: String, _ payload: ManagedValue?) -> some View {
        DisclosureGroup(label) {
            if let text = excerpt(payload) { Text(text).font(.footnote).textSelection(.enabled) }
            else { Text("无可查看的内容").font(.footnote).foregroundStyle(MolaTheme.muted) }
        }
        .font(.subheadline)
    }

    private func excerpt(_ payload: ManagedValue?) -> String? {
        guard let payload else { return nil }
        if let essay = payload["value"]?["input"]?["essay"]?.text, !essay.isEmpty { return essay }
        if let text = payload["text"]?.text, !text.isEmpty { return text }
        if let value = payload["value"], let data = try? value.stableData() {
            return String(data: data, encoding: .utf8)
        }
        return nil
    }

    private func resolve(_ conflict: ManagedSyncConflict, local: Bool) {
        do {
            try ManagedSyncCoordinator.resolve(conflict, useLocal: local, in: store)
            issue = nil
            workplace.requestSync()
        } catch { issue = error.localizedDescription }
    }

    private func resolveDraft(version: ManagedRemoteRecord, branch: ManagedValue, keepBranch: Bool) {
        do {
            try ManagedSyncCoordinator.resolveDraft(version, branch: branch, keepBranch: keepBranch, in: store)
            issue = nil
            workplace.requestSync()
        } catch { issue = error.localizedDescription }
    }
}

struct ManagedMediaView: View {
    let workplace: ManagedWorkspace
    let store: StudyStore
    @State private var current: UUID?
    @State private var issue: String?
    @State private var confirmDelete: ManagedMedia.Attachment?

    var body: some View {
        let assets = ManagedMedia.attachments(in: store.state, selection: ManagedSyncSelection(recordings: true, privateResources: true))
        MolaScreen(title: "录音和私人资料原件", section: .account) {
            if assets.isEmpty {
                LearningEmptyCard(title: "暂无原件", message: "已保存的录音和私人材料会显示在这里。")
            }
            ForEach(assets) { asset in
                assetCard(asset)
            }
            LearningInlineIssue(error: issue ?? workplace.issue)
        }
        .confirmationDialog("删除这份云端原件？", isPresented: Binding(get: { confirmDelete != nil }, set: {
            if !$0 { confirmDelete = nil }
        })) {
            Button("删除云端原件", role: .destructive) {
                if let asset = confirmDelete {
                    transfer(asset) { try await ManagedMedia.deleteFromCloud(asset, client: $0, store: store) }
                }
            }
            Button("返回", role: .cancel) {}
        } message: { Text("本机文件仍可使用。") }
    }

    private func assetCard(_ asset: ManagedMedia.Attachment) -> some View {
        let archive = store.state.managedSync
        let local = ManagedMedia.localExists(asset, in: store)
        let cloud = ManagedMedia.cloudReady(asset, in: store)
        let deleted = ManagedMedia.cloudDeleted(asset, in: store)
        let permitted = ManagedMedia.uploadSelected(asset, selection: archive?.selection)
        return MolaCard {
            Text(asset.label).font(.headline)
            LabeledContent("本机", value: local ? "已保存" : "需要下载")
            LabeledContent("云端", value: cloud ? "原件已验证" : deleted ? "已删除" : "未备份")
            if local, permitted, !cloud, !deleted, let reason = workplace.mediaUploadIssues[asset.id] {
                Text(reason).font(.footnote).foregroundStyle(MolaTheme.muted)
            }
            if current == asset.id {
                ProgressView("正在处理")
            } else if cloud {
                if !local {
                    MolaSecondaryButton("下载原件") { transfer(asset) { try await ManagedMedia.download(asset, client: $0, store: store) } }
                }
                Button("删除云端原件", role: .destructive) { confirmDelete = asset }
            } else if local, permitted, !deleted, archive?.enabled == true,
                      workplace.capabilities?.syncWrites != false, asset.contentType != nil {
                MolaSecondaryButton("备份原件") { transfer(asset) { try await workplace.uploadMedia(asset, client: $0, store: store) } }
            } else if local, asset.contentType == nil {
                Text("当前格式可在本机使用。").font(.footnote).foregroundStyle(MolaTheme.muted)
            }
        }
        .font(.subheadline)
        .disabled(current != nil || workplace.syncing)
    }

    private func transfer(_ asset: ManagedMedia.Attachment, operation: @escaping @MainActor (ManagedClient) async throws -> Void) {
        guard current == nil, let client = workplace.accountClient else { return }
        current = asset.id
        Task {
            defer { current = nil }
            do {
                try await operation(client)
                issue = nil
                workplace.requestSync(pull: true)
            } catch {
                let message = error.localizedDescription
                issue = workplace.mediaUploadIssues[asset.id] == message ? nil : message
            }
        }
    }
}
