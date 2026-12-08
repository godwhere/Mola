import SwiftUI

struct VocabularySettingsView: View {
    let store: StudyStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.managedWorkspace) private var managed
    @State private var settings = VocabularySettings()
    @State private var issue: String?
    @State private var downloadCode = ""
    @State private var downloadCodeStatus: String?

    var body: some View {
        NavigationStack {
            MolaListScreen(title: "词汇设置", section: .vocabulary) {
                Section("学习内容") {
                    let bookTitle = VocabularyCatalog.books.first { $0.id == settings.bookID }?.title ?? settings.bookID
                    MolaSelectionRow("词书", value: bookTitle, selection: $settings.bookID) {
                        ForEach(VocabularyCatalog.books) { Text($0.title).tag($0.id) }
                    }
                    .accessibilityIdentifier("vocabulary.settings.book")
                    .onChange(of: settings.bookID) { _, _ in settings.themeID = nil }
                    let themes = VocabularyCatalog.themes(forBookID: settings.bookID)
                    let themeTitle = themes.first { $0.id == settings.themeID }?.title ?? "全部主题"
                    MolaSelectionRow("主题", value: themeTitle, selection: $settings.themeID) {
                        Text("全部主题").tag(String?.none)
                        ForEach(themes) {
                            Text($0.title).tag(Optional($0.id))
                        }
                    }
                }
                Section("默认发音") {
                    Picker("口音", selection: $settings.preferredAccent) {
                        ForEach(VocabularyAccent.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Text("单词和例句均可分别试听英式与美式。").font(.footnote)
                }
                if let downloads = VocabularyRemoteDownloads.current {
                    Section("离线发音") {
                        ForEach(VocabularyCatalog.books) { book in
                            if let state = downloads.status(for: book.id) {
                                offlineBook(book, state: state, downloads: downloads)
                            }
                        }
                        if let issue = downloads.issue {
                            Text(issue).font(.footnote).foregroundStyle(.red)
                                .accessibilityIdentifier("vocabulary.offline.issue")
                        }
                    }
                }
                if let signer = VocabularySignerAccess.configured {
                    Section("下载授权") {
                        SecureField("授权码", text: $downloadCode)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("保存授权码") {
                            do {
                                try signer.save(downloadCode.trimmingCharacters(in: .whitespacesAndNewlines))
                                downloadCode = ""
                                downloadCodeStatus = "授权码已保存。"
                            } catch { downloadCodeStatus = error.localizedDescription }
                        }
                        .disabled(downloadCode.isEmpty)
                        if let downloadCodeStatus { Text(downloadCodeStatus).font(.footnote) }
                    }
                }
                Section {
                    Text("新的词书和主题从下一组词开始生效。").font(.footnote)
                    if let contentIssue = ImportedLearningCatalog.issue { Text(contentIssue).foregroundStyle(.red) }
                    if let issue { Text(issue).foregroundStyle(.red) }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        do { try VocabularyUseCases.saveSettings(settings, in: store); dismiss() }
                        catch { issue = error.localizedDescription }
                    }
                }
            }
            .onAppear { settings = store.state.vocabulary.settings }
        }
    }

    @ViewBuilder
    private func offlineBook(_ book: VocabularyBook, state: VocabularyRemoteDownloads.BookStatus,
                             downloads: VocabularyRemoteDownloads) -> some View {
        Text(book.title)
        if state.isReady {
            Label("可离线", systemImage: "checkmark.circle.fill")
                .accessibilityIdentifier("vocabulary.offline.ready")
        } else {
            let size = ByteCountFormatter.string(fromByteCount: Int64(state.remainingBytes), countStyle: .file)
            if state.isDownloading {
                ProgressView("正在下载英美发音", value: state.progress)
                    .accessibilityIdentifier("vocabulary.offline.progress")
                Button("暂停下载") { downloads.pause(book.id) }
                    .accessibilityIdentifier("vocabulary.offline.pause")
            } else {
                Button(state.canRemove ? "继续下载 · \(size)" : "下载整本词书 · \(size)") {
                    downloads.download(book.id, using: managed)
                }
                .disabled(downloads.isRestoring || downloads.runningBook != nil)
                .accessibilityIdentifier("vocabulary.offline.download")
            }
            Text("包含所有主题的英美单词和例句，使用 Wi-Fi 下载。").font(.footnote)
        }
        if state.canRemove && !state.isDownloading {
            Button("删除离线发音", role: .destructive) { downloads.remove(book.id) }
                .accessibilityIdentifier("vocabulary.offline.remove")
        }
    }
}
