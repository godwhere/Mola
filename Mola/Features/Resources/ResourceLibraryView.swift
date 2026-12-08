import SwiftUI

struct ResourceLibraryView: View {
    let store: StudyStore

    private enum Category: String, CaseIterable {
        case personal = "我的材料", courses = "课程资源", links = "外部链接"
    }

    @State private var category = Category.personal
    @State private var recovering: UUID?
    @State private var discard: PendingResourceImport?
    @State private var issue: String?
    @State private var receipt: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        MolaScreen(title: "我的资源库", section: .resources) {
            MolaDirectoryBar {
                Group {
                    if typeSize.isAccessibilitySize {
                        MolaCompactPicker("资源类别", value: category.rawValue, selection: $category) { categories }
                    } else {
                        Picker("资源类别", selection: $category) { categories }.pickerStyle(.segmented)
                    }
                }
                .accessibilityIdentifier("resources.categories")
                .frame(maxWidth: .infinity, alignment: .leading)
                NavigationLink {
                    ResourceImportView(store: store, startsWithLink: category == .links) { wasLink, message in
                        category = wasLink ? .links : .personal
                        receipt = message
                        issue = nil
                    }
                } label: {
                    Image(systemName: "plus").font(.headline)
                        .frame(width: 44, height: 44)
                        .background(MolaSection.resources.tint, in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain).foregroundStyle(MolaSection.resources.ink)
                .accessibilityLabel(category == .links ? "收藏链接" : "导入资源")
                .accessibilityIdentifier("resources.add")
            }

            switch category {
            case .personal:
                personal
            case .courses:
                courses
            case .links:
                localItems.filter { $0.kind == .link }.isEmpty
                    ? ResourceNotice(text: "收藏来源链接后，可从这里打开原页面。") : nil
                ForEach(localItems.filter { $0.kind == .link }) { item in resourceRow(item) }
            }

            if let receipt { ResourceNotice(text: receipt) }
            if let issue { ResourceNotice(text: issue, isError: true) }
            MolaCard(tint: MolaTheme.pale) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("私人资料保存在本机").font(.headline)
                        Text("可在内容与个人数据中导出原件。")
                            .font(.caption).foregroundStyle(MolaTheme.muted)
                    }
                    Spacer(minLength: 0)
                    MolaBrandSymbol(size: 38).accessibilityHidden(true)
                }
            }
        }
        .task {
            for pending in store.state.resources.pendingImports {
                if Task.isCancelled { return }
                await finish(pending.id)
            }
        }
        .confirmationDialog("放弃这次导入？", isPresented: Binding(
            get: { discard != nil },
            set: { if !$0 { discard = nil } }
        ), titleVisibility: .visible, presenting: discard) { pending in
            Button("放弃导入副本", role: .destructive) {
                do {
                    try ResourceUseCases.discardFailedImport(pending.id, in: store)
                    issue = nil
                } catch {
                    issue = error.localizedDescription
                }
                discard = nil
            }
        } message: { pending in
            Text("将删除「\(pending.resource.title)」尚未完成的本机导入副本。")
        }
    }

    @ViewBuilder private var categories: some View {
        ForEach(Category.allCases, id: \.self) { Text($0.rawValue).tag($0) }
    }

    private var localItems: [PersonalResource] { store.state.resources.items.reversed() }

    private var personal: some View {
        let files = localItems.filter { $0.kind != .link }
        let audio = files.filter { $0.kind == .audio }
        let revisedIDs = Set(store.state.resources.transcripts.map(\.resourceID))
        return Group {
            HStack(spacing: 8) {
                ResourceMetric(value: "\(files.count)", title: "本机材料")
                ResourceMetric(value: "\(audio.count)", title: "音频原件")
                ResourceMetric(value: "\(audio.filter { !revisedIDs.contains($0.id) }.count)", title: "待整理")
            }
            ForEach(store.state.resources.pendingImports) { pending in
                MolaCard(tint: MolaTheme.peach) {
                    Text(pending.resource.title).font(.headline)
                    Text("有一份已确认的副本待登记。").font(.footnote)
                    if recovering == pending.id {
                        ProgressView("正在恢复导入")
                    } else {
                        MolaSecondaryButton("恢复导入") { Task { await finish(pending.id) } }
                        Button("放弃导入", role: .destructive) { discard = pending }
                            .font(.subheadline).frame(minHeight: 44)
                    }
                }
            }
            if files.isEmpty {
                ResourceNotice(text: "可从文件导入自己的录音、纯文本和个人练习包。")
            }
            ForEach(files) { item in resourceRow(item) }
        }
    }

    private var courses: some View {
        Group {
            Text("内置听力材料").font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(LearningCatalog.allMaterials) { material in
                let test = LearningCatalog.listeningTests.first { $0.material.id == material.id }
                NavigationLink {
                    if let test { ListeningMaterialDetail(store: store, test: test) }
                    else { CourseListeningMaterialView(store: store, material: material) }
                } label: {
                    MolaCard {
                        MolaRow(material.title,
                                subtitle: "\(test == nil ? "短听力素材" : "听力测试题组") · 合成录音 · v\(material.version)",
                                icon: "headphones")
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func resourceRow(_ item: PersonalResource) -> some View {
        NavigationLink {
            ResourceDetailView(store: store, resourceID: item.id)
        } label: {
            MolaCard {
                MolaRow(item.title, subtitle: subtitle(for: item), icon: item.kind.icon)
            }
        }
        .buttonStyle(.plain)
    }

    private func subtitle(for item: PersonalResource) -> String {
        var parts = [item.kind.title, item.source.kind.title]
        if let clip = item.audio {
            parts.append(resourceDuration(clip.durationMs))
            if store.state.resources.transcripts.contains(where: { $0.resourceID == item.id }) {
                parts.append("有转录修订")
            } else if item.transcriptOriginal != nil {
                parts.append("有文字原件")
            }
        } else if item.kind != .link {
            parts.append(resourceBytes(item.byteCount))
        }
        return parts.joined(separator: " · ")
    }

    private func finish(_ id: UUID) async {
        guard recovering == nil else { return }
        recovering = id
        defer { recovering = nil }
        do {
            let item = try await ResourceUseCases.finishImport(id, in: store)
            receipt = "已恢复导入「\(item.title)」。"
            issue = nil
        } catch is CancellationError {
            return
        } catch {
            issue = error.localizedDescription
        }
    }
}

struct ResourceDetailView: View {
    let store: StudyStore
    let resourceID: UUID

    var body: some View {
        if let resource = store.state.resources.items.first(where: { $0.id == resourceID }) {
            if resource.kind == .audio {
                AudioWorkbenchView(store: store, resource: resource)
            } else {
                TextResourceView(store: store, resource: resource)
            }
        } else {
            MolaScreen(title: "学习资料", section: .resources) {
                ResourceNotice(text: "此资料已从本机档案移除。")
            }
        }
    }
}

private struct TextResourceView: View {
    let store: StudyStore
    let resource: PersonalResource

    @State private var text: String?
    @State private var package: PersonalContentPackage?
    @State private var issue: String?

    var body: some View {
        MolaScreen(title: resource.title, subtitle: "\(resource.kind.title) · v\(resource.version)", section: .resources) {
            if let text {
                MolaCard { Text(text).textSelection(.enabled) }
            } else if let package {
                Text("个人练习 · \(package.items.count) 道题").font(.headline)
                ForEach(package.items) { PersonalPackageQuestion(question: $0) }
            } else if let issue {
                ResourceNotice(text: issue, isError: true)
            } else if resource.kind != .link {
                ProgressView("正在读取资料")
            }
            ResourceSourceCard(source: resource.source)
            if resource.kind == .link, let url = resource.source.url {
                Link(destination: url) {
                    MolaActionLabel("打开原页面", icon: "arrow.up.right")
                }
                .buttonStyle(MolaActionStyle(prominent: true))
                FavoriteButton(store: store, item: .resourceLink(resource), title: "网页", identifier: "resources.favoriteLink")
            }
        }
        .task(id: resource.id) {
            let media = store.mediaDirectory
            do {
                if resource.kind == .text {
                    text = try await performResourceIO { try ResourceFiles.text(for: resource, mediaDirectory: media) }
                } else if resource.kind == .studyPackage {
                    package = try await performResourceIO { try ResourceFiles.package(for: resource, mediaDirectory: media) }
                }
            } catch is CancellationError {
                return
            } catch {
                issue = error.localizedDescription
            }
        }
    }
}

struct ResourceSourceCard: View {
    let source: ResourceSource
    var title = "来源"

    var body: some View {
        MolaCard(tint: MolaTheme.pale) {
            Text(title).font(.headline)
            Text(source.scopeLabel).font(.subheadline)
            if !source.author.isEmpty {
                Text("作者或权利人 · \(source.author)").font(.footnote).foregroundStyle(MolaTheme.muted)
            }
            if let url = source.url {
                Text(url.absoluteString).font(.footnote).foregroundStyle(MolaTheme.muted).textSelection(.enabled)
            }
            if !source.evidence.isEmpty {
                Text(source.evidence).font(.footnote).foregroundStyle(MolaTheme.muted).textSelection(.enabled)
            }
        }
    }
}

private struct PersonalPackageQuestion: View {
    let question: PersonalContentPackage.Question
    @State private var selection: String?

    var body: some View {
        MolaCard {
            if let passage = question.passage {
                Text(passage).font(.subheadline).textSelection(.enabled)
            }
            Text(question.prompt).font(.headline)
            ForEach(question.options) { option in
                Button {
                    selection = option.id
                } label: {
                    Label(option.text, systemImage: selection == option.id ? "largecircle.fill.circle" : "circle")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == option.id ? .isSelected : [])
            }
            if let selection {
                let correct = selection == question.answer.optionID
                Label(correct ? "回答正确" : "再看看解析", systemImage: correct ? "checkmark.circle" : "info.circle")
                    .font(.subheadline.weight(.semibold))
                Text(question.explanation).font(.subheadline)
            }
            Text("来源 · \(question.rights.holder)").font(.footnote).foregroundStyle(MolaTheme.muted)
        }
    }
}

func resourceDuration(_ milliseconds: Int64) -> String {
    let seconds = max(0, milliseconds / 1_000)
    return String(format: "%lld:%02lld", seconds / 60, seconds % 60)
}


struct CourseListeningMaterialView: View {
    let store: StudyStore
    let material: ListeningMaterial
    @State private var showsTranscript = false
    @State private var issue: String?

    var body: some View {
        MolaScreen(title: material.title, subtitle: "短听力素材 · 自编合成音频", section: .resources) {
            ListeningAudioControls(material: material, segmentPicker: true, willPlay: recordExposure)
            MolaSecondaryButton(showsTranscript ? "隐藏音轨原文" : "显示音轨原文") {
                do {
                    if !showsTranscript { try recordExposure() }
                    showsTranscript.toggle()
                    issue = nil
                } catch { issue = error.localizedDescription }
            }
            if showsTranscript {
                MolaCard { Text(material.transcript).textSelection(.enabled) }
            }
            LearningInlineIssue(error: issue)
        }
    }

    private func recordExposure() throws {
        try store.update { $0.learning.observeCourseResource(material, at: .now) }
    }
}
