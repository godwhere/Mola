import SwiftUI
import UniformTypeIdentifiers

struct ResourceImportView: View {
    let store: StudyStore
    let onImported: (_ wasLink: Bool, _ receipt: String) -> Void

    private enum Entry: String, Hashable {
        case file, link
    }

    private enum Selection {
        case primary, transcript

        var acceptedTypes: [UTType] {
            switch self {
            case .primary: [.audio, .plainText, .json]
            case .transcript: [.plainText]
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var entry: Entry
    @State private var choosing = false
    @State private var selection: Selection = .primary
    @State private var prepared: PreparedResourceFiles?
    @State private var profile: ResourceUseCases.ProfileSnapshot?
    @State private var title = ""
    @State private var source = ResourceSource(kind: .external)
    @State private var transcriptSource = ResourceSource(kind: .external)
    @State private var busy = false
    @State private var work: Task<Void, Never>?
    @State private var issue: String?

    init(
        store: StudyStore,
        startsWithLink: Bool = false,
        onImported: @escaping (_ wasLink: Bool, _ receipt: String) -> Void
    ) {
        self.store = store
        self.onImported = onImported
        _entry = State(initialValue: startsWithLink ? .link : .file)
    }

    var body: some View {
        MolaScreen(title: "导入与来源", subtitle: "保留自己选取的原件与来源信息", section: .resources) {
            Picker("导入方式", selection: $entry) {
                Text("从文件导入").tag(Entry.file)
                Text("收藏网页").tag(Entry.link)
            }
            .pickerStyle(.segmented)
            .disabled(busy)

            if entry == .file {
                selectedFiles
            }

            MolaCard {
                Text("来源与用途").font(.headline).accessibilityAddTraits(.isHeader)
                TextField("资料名称", text: $title)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("资料名称")
                SourceFields(source: $source)
                if entry == .file, prepared?.transcriptOriginal != nil {
                    DisclosureGroup("另录文字原件来源") {
                        SourceFields(source: $transcriptSource)
                            .padding(.top, 8)
                    }
                }
            }
            .disabled(busy)

            MolaCard(tint: MolaTheme.pale) {
                Text(entry == .link ? "仅收藏网址" : "原件保存在本机").font(.headline)
                Text(entry == .link ? "可从收藏或资源库打开原网页。" : "保留文件副本，可随后整理转录与时间段。")
                    .font(.subheadline).foregroundStyle(MolaTheme.muted)
            }

            if let issue { ResourceNotice(text: issue, isError: true) }
            if busy { ProgressView("正在校验并保存资料") }
            MolaButton(entry == .link ? "收藏链接" : "确认导入本机", icon: entry == .link ? "link" : "arrow.down.doc") {
                confirm()
            }
            .disabled(busy || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                      (entry == .file && prepared == nil) || (entry == .link && source.address.isEmpty))
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: selection.acceptedTypes) { result in
            switch result {
            case let .success(url): prepareFile(url, as: selection)
            case let .failure(error): issue = error.localizedDescription
            }
        }
        .onChange(of: entry) { _, value in
            if value == .link { source.kind = .external }
        }
        .onDisappear {
            work?.cancel()
            if let prepared, !store.state.resources.pendingImports.contains(where: { $0.id == prepared.id }) {
                ResourceFiles.discardPrepared(id: prepared.id, mediaDirectory: store.mediaDirectory)
            }
        }
    }

    private var selectedFiles: some View {
        Group {
            if let prepared {
                MolaCard(tint: MolaTheme.pale) {
                    Text("已选择的文件").font(.headline).accessibilityAddTraits(.isHeader)
                    MolaRow(prepared.original.originalName, subtitle: fileSummary(prepared),
                            icon: prepared.kind.icon, showsChevron: false)
                    if let transcript = prepared.transcriptOriginal {
                        MolaRow(transcript.originalName, subtitle: "原始稿件 · \(resourceBytes(transcript.byteCount))",
                                icon: "doc.text", showsChevron: false)
                    }
                    if let package = prepared.package {
                        Text("\(package.id) · v\(package.version) · \(package.itemCount) 题")
                            .font(.caption).foregroundStyle(MolaTheme.muted)
                    }
                    if isDuplicate(prepared) {
                        Text("已找到相同内容，确认后复用现有资料。")
                            .font(.caption).foregroundStyle(MolaTheme.muted)
                    }
                }
                if prepared.kind == .audio {
                    MolaSecondaryButton(prepared.transcriptOriginal == nil ? "添加可选文字稿" : "更换文字稿", icon: "doc.badge.plus") {
                        choose(.transcript)
                    }
                    .disabled(busy || isConfirmed(prepared))
                }
            } else {
                ResourceNotice(text: "支持常见音频、UTF-8 纯文本和个人 JSON 练习包。")
            }
            MolaSecondaryButton(prepared == nil ? "从文件选择" : "更换文件", icon: "folder") { choose(.primary) }
                .disabled(busy)
        }
    }

    private func choose(_ mode: Selection) {
        issue = nil
        selection = mode
        choosing = true
    }

    private func prepareFile(_ url: URL, as target: Selection) {
        guard !busy else { return }
        busy = true
        issue = nil
        let directory = store.mediaDirectory
        let captured = ResourceUseCases.ProfileSnapshot(store)
        let preceding = prepared
        work = Task {
            defer { busy = false; work = nil }
            do {
                let next: PreparedResourceFiles
                switch target {
                case .primary:
                    next = try await performResourceIO {
                        try ResourceFiles.prepare(selected: url, additionalTranscript: nil, mediaDirectory: directory)
                    }
                case .transcript:
                    guard let preceding else { return }
                    next = try await performResourceIO {
                        try ResourceFiles.stageTranscript(url, for: preceding, mediaDirectory: directory)
                    }
                }
                do {
                    try Task.checkCancellation()
                    try captured.validate(against: store)
                }
                catch {
                    ResourceFiles.discardPrepared(id: next.id, mediaDirectory: directory)
                    throw error
                }
                if let preceding, preceding.id != next.id, !isConfirmed(preceding) {
                    ResourceFiles.discardPrepared(id: preceding.id, mediaDirectory: directory)
                }
                if title.isEmpty || title == preceding?.defaultTitle { title = next.defaultTitle }
                prepared = next
                profile = captured
            } catch is CancellationError {
                return
            } catch {
                issue = error.localizedDescription
            }
        }
    }

    private func confirm() {
        issue = nil
        if entry == .link {
            do {
                try ResourceUseCases.addLink(title: title, source: source, in: store)
                onImported(true, "已保存来源链接。")
                dismiss()
            } catch {
                issue = error.localizedDescription
            }
            return
        }
        guard let prepared, let profile else { return }
        let duplicate = isDuplicate(prepared)
        busy = true
        work = Task {
            defer { busy = false; work = nil }
            do {
                let item = try await ResourceUseCases.confirmImport(
                    prepared, title: title, source: source,
                    transcriptSource: prepared.transcriptOriginal == nil ? nil : transcriptSource,
                    profile: profile, in: store
                )
                onImported(false, duplicate ? "已找到「\(item.title)」。" : "「\(item.title)」已保存至本机。")
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                issue = error.localizedDescription
            }
        }
    }

    private func isConfirmed(_ prepared: PreparedResourceFiles) -> Bool {
        store.state.resources.pendingImports.contains { $0.id == prepared.id }
    }

    private func isDuplicate(_ prepared: PreparedResourceFiles) -> Bool {
        store.state.resources.items.contains {
            $0.original?.sha256 == prepared.original.sha256 &&
                $0.transcriptOriginal?.sha256 == prepared.transcriptOriginal?.sha256
        }
    }

    private func fileSummary(_ prepared: PreparedResourceFiles) -> String {
        var parts = [prepared.kind.title, resourceBytes(prepared.original.byteCount)]
        if let audio = prepared.audio { parts.append(resourceDuration(audio.durationMs)) }
        return parts.joined(separator: " · ")
    }
}

private struct SourceFields: View {
    @Binding var source: ResourceSource

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            MolaSelectionRow("来源类别", value: source.kind.title, selection: $source.kind) {
                ForEach(ResourceSourceKind.allCases) { kind in Text(kind.title).tag(kind) }
            }
            TextField("作者或权利人（可选）", text: $source.author)
                .textFieldStyle(.roundedBorder)
            TextField("来源网址", text: $source.address)
                .textFieldStyle(.roundedBorder)
                .textContentType(.URL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("许可、取得方式或说明（可选）", text: $source.evidence, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(2 ... 5)
        }
    }
}
