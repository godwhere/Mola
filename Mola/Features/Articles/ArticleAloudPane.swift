import AVFoundation
import SwiftUI

struct ArticleAloudPane: View {
    let store: StudyStore
    let article: ArticleContent
    @State private var model: ArticleRecordingModel
    @State private var paragraphID: String?
    @State private var confirmsDiscard = false
    @Environment(\.scenePhase) private var scene

    init(store: StudyStore, article: ArticleContent, initialParagraphID: String?) {
        self.store = store
        self.article = article
        _model = State(initialValue: ArticleRecordingModel(store: store))
        _paragraphID = State(initialValue: initialParagraphID)
    }

    private var selectedParagraphs: [ArticleParagraph] {
        article.paragraphs.filter { paragraphID == nil || $0.id == paragraphID }
    }
    private var recordings: [ArticleRecording] {
        store.state.articles.recordings.filter { $0.article.key == article.key }
    }
    private var previousRecordingID: UUID? { recordings.last { $0.paragraphID == paragraphID }?.id }
    private var ownPending: ArticleRecordingSession? {
        guard let pending = store.state.articles.pendingRecording, pending.article.key == article.key else { return nil }
        return pending
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            MolaCard {
                let paragraph = article.paragraphs.firstIndex { $0.id == paragraphID }
                MolaSelectionRow("朗读范围", value: paragraph.map { "第 \($0 + 1) 段" } ?? "全文",
                                 selection: Binding(get: { paragraphID }, set: {
                    ArticleNarrationPlayer.shared.stop()
                    paragraphID = $0
                })) {
                    Text("全文").tag(String?.none)
                    ForEach(Array(article.paragraphs.enumerated()), id: \.element.id) { index, paragraph in
                        Text("第 \(index + 1) 段").tag(Optional(paragraph.id))
                    }
                }.disabled(model.isBusy || ownPending != nil)
                Text(paragraphID == nil ? "全文最长录制 6 分钟，也可逐段完成。" : "本段最长录制 2 分钟。")
                    .font(.footnote).foregroundStyle(MolaTheme.muted)
                if store.state.articles.hasCompletedAloud(article) {
                    Label("全文朗读已完成", systemImage: "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(MolaTheme.brand)
                }
                recordingControls
            }
            ArticleNarrationControls(article: article, paragraphID: paragraphID, enabled: !model.isBusy)
            if let error = model.errorMessage { ResourceNotice(text: error, isError: true) }
            ForEach(selectedParagraphs) { paragraph in
                MolaCard {
                    Text("第 \((article.paragraphs.firstIndex { $0.id == paragraph.id } ?? 0) + 1) 段")
                        .font(.caption.weight(.semibold)).foregroundStyle(MolaTheme.muted)
                    ArticleParagraphText(store: store, paragraph: paragraph, lookupEnabled: !model.isBusy)
                }
            }
            if !recordings.isEmpty {
                Text("朗读记录 · 每次重录均保留").font(.headline)
                ForEach(recordings.reversed()) { recording in
                    NavigationLink {
                        ArticleRecordingDetail(store: store, recordingID: recording.id)
                    } label: {
                        MolaCard {
                            MolaRow(recording.scopeTitle,
                                    subtitle: "\(recording.completion.title) · \(SpeakingUseCases.clockText(recording.duration))",
                                    icon: "waveform")
                            Text(recording.date, style: .date).font(.caption).foregroundStyle(MolaTheme.muted)
                        }
                    }.buttonStyle(.plain)
                }
            }
        }
        .onAppear { if let pending = ownPending { paragraphID = pending.paragraphID } }
        .onChange(of: scene) { _, phase in
            if phase == .background { model.leave(interruption: .background) }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main)) { notification in
            if let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
               AVAudioSession.InterruptionType(rawValue: raw) == .began { model.leave(interruption: .audioSession) }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main)) { notification in
            if let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
               let reason = AVAudioSession.RouteChangeReason(rawValue: raw),
               reason == .oldDeviceUnavailable || reason == .newDeviceAvailable {
                model.leave(interruption: .routeChanged)
            }
        }
        .onDisappear { model.leave(interruption: .leftPage) }
        .confirmationDialog("丢弃这段尚未保存的录音？", isPresented: $confirmsDiscard, titleVisibility: .visible) {
            Button("丢弃录音", role: .destructive) { model.discardPendingRecording() }
            Button("保留", role: .cancel) {}
        }
    }

    @ViewBuilder private var recordingControls: some View {
        if model.phase == .requestingPermission {
            ProgressView("正在请求麦克风权限")
        } else if model.isCapturing {
            Text("录音中 · \(SpeakingUseCases.clockText(model.elapsed))")
                .font(.headline).accessibilityIdentifier("articles.recording")
            ProgressView(value: model.inputLevel).accessibilityLabel("麦克风输入音量")
            MolaButton("已读完所选范围，保存", icon: "checkmark") { model.finish(completed: true) }
                .accessibilityIdentifier("articles.finishAloud")
            MolaSecondaryButton("提前结束，保存片段") { model.finish(completed: false) }
        } else if model.phase == .finalizing {
            ProgressView("正在保存录音")
        } else if let pending = ownPending {
            Text("上次朗读尚未保存。恢复时将标记为中断片段。")
                .font(.subheadline)
            Text(pending.paragraphID == nil ? "范围：全文" : "范围：单段").font(.footnote)
            MolaButton("恢复录音片段", icon: "arrow.clockwise") {
                ArticleNarrationPlayer.shared.stop()
                model.recover()
            }
            MolaSecondaryButton("丢弃待恢复录音") { confirmsDiscard = true }
        } else if let pending = store.state.articles.pendingRecording {
            NavigationLink {
                ArticleDetail(store: store, article: pending.article, initialMode: .aloud, initialParagraphID: pending.paragraphID)
            } label: {
                Text("先处理「\(pending.article.title)」的待恢复录音")
            }
        } else {
            if let savedID = model.completedRecordingID {
                NavigationLink {
                    ArticleRecordingDetail(store: store, recordingID: savedID)
                } label: {
                    Label("录音已保存，去回听与自评", systemImage: "play.circle.fill")
                }.accessibilityIdentifier("articles.playSaved")
            }
            MolaButton(previousRecordingID == nil ? "开始朗读录音" : "再读一次，保留旧版", icon: "mic") {
                ArticleNarrationPlayer.shared.stop()
                Task { await model.start(article: article, paragraphID: paragraphID, previousRecordingID: previousRecordingID) }
            }.accessibilityIdentifier("articles.startAloud")
            Text("仅在开始录音时申请麦克风权限。拒绝后仍可返回阅读。到时自动保存为未完成片段。")
                .font(.caption).foregroundStyle(MolaTheme.muted)
        }
    }
}
