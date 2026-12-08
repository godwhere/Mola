import SwiftUI
import UniformTypeIdentifiers

struct DataManagementView: View {
    let store: StudyStore

    private enum Section: String, Hashable {
        case content, backup
    }

    private enum Confirmation {
        case export, restore, reset

        var title: String {
            switch self {
            case .export: "选择导出范围"
            case .restore: "替换本机档案？"
            case .reset: "删除本机个人学习数据？"
            }
        }

        var message: String {
            switch self {
            case .export: "备份含私人学习数据，文件未加密。请保存到自己可控制的位置。"
            case .restore: "将载入所选备份的学习记录、资料原件和备份内的口语、文章朗读录音。"
            case .reset: "将删除本机学习记录、进度、导入原件与作答录音。可先导出备份。AI 凭证由 AI 设置管理。"
            }
        }
    }

    @State private var section: Section = .content
    @State private var confirmation: Confirmation?
    @State private var showsImporter = false
    @State private var showsExporter = false
    @State private var export: MolaBackupExport?
    @State private var exportRevision: Int?
    @State private var safetyBackupRevision: Int?
    @State private var preview: PreparedBackupRestore?
    @State private var checkingFile = false
    @State private var preparingExport = false
    @State private var work: Task<Void, Never>?
    @State private var notice: String?
    @State private var issue: String?

    var body: some View {
        MolaScreen(title: "内容与个人数据", subtitle: "学习材料与本机档案", section: .resources) {
            Picker("内容与数据", selection: $section) {
                Text("内容包").tag(Section.content)
                Text("备份与恢复").tag(Section.backup)
            }
            .pickerStyle(.segmented)

            if section == .content {
                contentDetails
            } else {
                backupDetails
            }
            if let notice { ResourceNotice(text: notice) }
            if let issue { ResourceNotice(text: issue, isError: true) }
            if preparingExport { ProgressView("正在校验文件并制作备份") }
            if checkingFile { ProgressView("正在验证所选备份") }
            if preview == nil {
                MolaButton("导出个人学习备份", icon: "square.and.arrow.up") {
                    confirmation = .export
                }
                .disabled(isBusy)
            }
        }
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.molaBackup]) { result in
            switch result {
            case let .success(url): validateBackup(at: url)
            case let .failure(error): issue = error.localizedDescription
            }
        }
        .fileExporter(isPresented: $showsExporter, item: export, contentTypes: [.molaBackup],
                      defaultFilename: exportRevision == nil ? "雅思魔啦学习备份" : "雅思魔啦恢复前备份",
                      onCompletion: finishExport, onCancellation: discardExport)
        .confirmationDialog(confirmation?.title ?? "", isPresented: Binding(
            get: { confirmation != nil },
            set: { if !$0 { confirmation = nil } }
        ), titleVisibility: .visible, presenting: confirmation) { action in
            switch action {
            case .export:
                Button("学习记录、导入原件和录音") { makeExport(includeRecordings: true, beforeRestore: false) }
                Button("学习记录和导入原件") { makeExport(includeRecordings: false, beforeRestore: false) }
            case .restore:
                Button("恢复并替换", role: .destructive, action: restore)
            case .reset:
                Button("删除学习档案", role: .destructive, action: reset)
            }
            Button("取消", role: .cancel) {}
        } message: { action in
            Text(action.message)
        }
        .onDisappear {
            if !showsExporter {
                work?.cancel()
                discardPreview()
            }
        }
    }

    private var isBusy: Bool { preparingExport || checkingFile || showsExporter }

    private var contentDetails: some View {
        Group {
            MolaCard(tint: MolaTheme.pale) {
                Text("内置学习与测试内容").font(.headline)
                Text("内置课程 · 可离线练习")
                    .font(.subheadline).foregroundStyle(MolaTheme.muted)
                Text("含词汇、短口语、短听力与四科测试。")
                    .font(.footnote).foregroundStyle(MolaTheme.muted)
            }
            NavigationLink {
                ResourceLibraryView(store: store)
            } label: {
                MolaCard {
                    MolaRow("我的资源库", subtitle: "导入音频、原文或个人练习包", icon: "folder")
                }
            }
            .buttonStyle(.plain)
            NavigationLink {
                ResourceStorageView(store: store)
            } label: {
                MolaCard {
                    MolaRow("离线与存储", subtitle: "查看原件、录音和缓存占用", icon: "internaldrive")
                }
            }
            .buttonStyle(.plain)
            latestBackup
            MolaSecondaryButton("恢复与清理", icon: "clock.arrow.circlepath") { section = .backup }
        }
    }

    private var latestBackup: some View {
        MolaCard(tint: MolaTheme.pale) {
            if let latest = store.state.resources.lastBackupDate {
                Text("最近一次导出").font(.headline)
                Text(latest.formatted(date: .abbreviated, time: .shortened))
                    .font(.subheadline).foregroundStyle(MolaTheme.muted)
            } else {
                Text("尚未导出备份").font(.headline)
            }
            Text("包含本机学习档案和导入原件，可选择附带口语与文章朗读录音。")
                .font(.footnote).foregroundStyle(MolaTheme.muted)
        }
    }

    private var backupDetails: some View {
        Group {
            latestBackup
            if let preview {
                restoreCard(preview)
            } else if store.managedAccountID == nil {
                ForEach(ManagedMigration.savedRecoveryCopies(in: store), id: \.self) { archive in
                    ShareLink(item: archive) {
                        MolaRow("导出迁移恢复副本", subtitle: String(archive.lastPathComponent.prefix(8)), icon: "square.and.arrow.up")
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("managed.archivedRecovery")
                }
                MolaSecondaryButton("选择备份恢复", icon: "arrow.down.doc") {
                    issue = nil
                    notice = nil
                    showsImporter = true
                }
                .disabled(isBusy)

                Button("删除本机学习数据", role: .destructive) { confirmation = .reset }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
                    .disabled(isBusy)
            }
        }
    }

    private func restoreCard(_ preview: PreparedBackupRestore) -> some View {
        MolaCard {
            Text("验证通过").font(.headline)
            Text(preview.date.formatted(date: .abbreviated, time: .shortened))
                .font(.subheadline).foregroundStyle(MolaTheme.muted)
            Text("\(preview.state.activity.count) 条学习记录 · \(preview.state.resources.items.count) 项资料 · \(preview.savedRecordings) 份录音")
                .font(.subheadline)
            if preview.omittedRecordings > 0 {
                Text("\(preview.omittedRecordings) 次口语练习仅含记录。")
                    .font(.footnote).foregroundStyle(MolaTheme.muted)
            }
            Text(resourceBytes(preview.mediaBytes))
                .font(.footnote).foregroundStyle(MolaTheme.muted)
            if safetyBackupRevision == store.revisionCount {
                MolaButton("恢复并替换本机档案", icon: "arrow.clockwise") { confirmation = .restore }
            } else {
                Text("恢复前请保存当前档案与原件，以便需要时找回。")
                    .font(.footnote).foregroundStyle(MolaTheme.muted)
                MolaButton("先导出当前档案", icon: "square.and.arrow.up") {
                    makeExport(includeRecordings: true, beforeRestore: true)
                }
                .disabled(isBusy)
            }
            MolaSecondaryButton("取消恢复") { discardPreview() }.disabled(isBusy)
        }
    }

    private func makeExport(includeRecordings: Bool, beforeRestore: Bool) {
        issue = nil
        notice = nil
        if beforeRestore {
            do { try ResourceUseCases.checkCanReplace(store) }
            catch { issue = error.localizedDescription; return }
        }
        let revision = store.revisionCount
        let profile = ResourceUseCases.ProfileSnapshot(store)
        preparingExport = true
        work = Task {
            defer { preparingExport = false; work = nil }
            do {
                let backup = try await ResourceUseCases.createBackup(from: store, includeRecordings: includeRecordings)
                do {
                    try Task.checkCancellation()
                    try profile.validate(against: store)
                }
                catch { backup.discard(); throw error }
                export = backup
                exportRevision = beforeRestore ? revision : nil
                showsExporter = true
            } catch is CancellationError {
                return
            } catch {
                issue = error.localizedDescription
            }
        }
    }

    private func finishExport(_ result: Result<URL, Error>) {
        defer { discardExport() }
        switch result {
        case .success:
            let sameSnapshot = exportRevision == store.revisionCount
            notice = "学习备份已导出。"
            guard let date = export?.date else { return }
            do { try store.update { $0.resources.lastBackupDate = date } }
            catch { issue = "备份已保存。导出时间记录失败：\(error.localizedDescription)" }
            if sameSnapshot { safetyBackupRevision = store.revisionCount }
        case let .failure(error):
            issue = error.localizedDescription
        }
    }

    private func discardExport() {
        export?.discard()
        export = nil
        exportRevision = nil
    }

    private func validateBackup(at url: URL) {
        checkingFile = true
        let media = store.mediaDirectory
        let profile = ResourceUseCases.ProfileSnapshot(store)
        work = Task {
            defer { checkingFile = false; work = nil }
            do {
                let verified = try await performResourceIO { try MolaBackupFile.prepareRestore(from: url, beside: media) }
                do {
                    try Task.checkCancellation()
                    try profile.validate(against: store)
                }
                catch { verified.discard(); throw error }
                discardPreview()
                preview = verified
                section = .backup
            } catch is CancellationError {
                return
            } catch {
                issue = error.localizedDescription
            }
        }
    }

    private func discardPreview() {
        preview?.discard()
        preview = nil
        safetyBackupRevision = nil
    }

    private func restore() {
        guard let preview, let safetyBackupRevision else { return }
        do {
            try ResourceUseCases.restore(preview, savedRevision: safetyBackupRevision, in: store)
            discardPreview()
            notice = "已恢复所选学习备份。"
            issue = nil
        } catch {
            issue = error.localizedDescription
            if !FileManager.default.fileExists(atPath: preview.stagedMedia.path) { discardPreview() }
        }
    }

    private func reset() {
        do {
            try store.reset()
            discardPreview()
            notice = "已删除本机学习数据。"
            issue = nil
        } catch {
            issue = error.localizedDescription
        }
    }
}

struct ResourceStorageView: View {
    let store: StudyStore

    private struct StorageUsage: Sendable {
        let imports: Int64
        let recordings: Int64
        let caches: Int64
        let builtIn: Int64

        var total: Int64 { imports + recordings + caches + builtIn }
    }

    @State private var totals: StorageUsage?
    @State private var confirmsCacheCleanup = false
    @State private var issue: String?
    @State private var notice: String?

    var body: some View {
        MolaScreen(title: "离线与存储", subtitle: "查看本机主要媒体与可清理缓存", section: .resources) {
            if let totals {
                HStack(spacing: 8) {
                    ResourceMetric(value: resourceBytes(totals.total), title: "媒体占用")
                    ResourceMetric(value: resourceBytes(totals.caches), title: "可清理缓存")
                }
                Text("占用分类").font(.headline).accessibilityAddTraits(.isHeader)
                usage("内置课程", subtitle: "随 App 提供，设备离线可用", icon: "book.closed", size: totals.builtIn)
                usage("私人原件", subtitle: "来自本机资料库", icon: "folder", size: totals.imports)
                usage("本人作答录音", subtitle: "含本机等待恢复的录音", icon: "mic", size: totals.recordings)
                usage("临时缓存", subtitle: "应用可重新生成", icon: "arrow.clockwise", size: totals.caches)
                MolaCard(tint: MolaTheme.pale) {
                    Text("原件恢复").font(.headline)
                    Text("可从内容与个人数据导出原件及录音。系统设备备份由 iOS 设置管理。")
                        .font(.subheadline).foregroundStyle(MolaTheme.muted)
                }
                if totals.caches > 0 {
                    MolaButton("清理可重建缓存", icon: "trash") { confirmsCacheCleanup = true }
                }
            } else if issue == nil {
                ProgressView("正在统计占用")
            }
            if let issue { ResourceNotice(text: issue, isError: true) }
            if let notice { ResourceNotice(text: notice) }
        }
        .task(id: store.replacementCount, refresh)
        .confirmationDialog("清理可重建缓存？", isPresented: $confirmsCacheCleanup, titleVisibility: .visible) {
            Button("清理缓存", role: .destructive) {
                Task {
                    do {
                        try ResourceUseCases.clearCache(in: store)
                        notice = "缓存已清理。"
                        await refresh()
                    } catch {
                        issue = error.localizedDescription
                    }
                }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func usage(_ title: String, subtitle: String, icon: String, size: Int64) -> some View {
        MolaCard {
            MolaRow(title, subtitle: subtitle, icon: icon, detail: resourceBytes(size), showsChevron: false)
        }
    }

    private func refresh() async {
        issue = nil
        let media = store.mediaDirectory
        let cache = store.cacheDirectory
        let recovery = media.deletingLastPathComponent().appendingPathComponent("SpeakingRecovery")
        let builtInFiles = LearningCatalog.allMaterials.compactMap(ListeningAudio.sourceURL)
        do {
            totals = try await performResourceIO {
                try StorageUsage(
                    imports: ResourceFiles.storageBytes(at: media.appendingPathComponent("Imports"))
                        + ResourceFiles.storageBytes(at: ResourceFiles.stagingRoot(for: media)),
                    recordings: ResourceFiles.storageBytes(at: media.appendingPathComponent("Recordings"))
                        + ResourceFiles.storageBytes(at: recovery),
                    caches: ResourceFiles.storageBytes(at: cache),
                    builtIn: Set(builtInFiles).reduce(0) { try $0 + ResourceFiles.existingFileSize($1) }
                )
            }
        } catch is CancellationError {
            return
        } catch {
            issue = error.localizedDescription
        }
    }
}

struct ResourceNotice: View {
    let text: String
    var isError = false

    var body: some View {
        MolaCard(tint: isError ? MolaTheme.peach : MolaTheme.pale) {
            Label(text, systemImage: isError ? "exclamationmark.circle" : "info.circle")
                .font(.subheadline)
                .foregroundStyle(isError ? MolaTheme.error : MolaTheme.ink)
        }
    }
}

struct ResourceMetric: View {
    let value: String
    let title: String

    var body: some View {
        VStack(spacing: 4) {
            Text(value).font(.headline).foregroundStyle(MolaTheme.ink)
            Text(title).font(.caption).foregroundStyle(MolaTheme.muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .padding(.horizontal, 4)
        .background(MolaTheme.pale, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}

func resourceBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}
