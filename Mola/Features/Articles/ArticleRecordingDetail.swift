import AVFoundation
import SwiftUI

struct ArticleRecordingDetail: View {
    let store: StudyStore
    let recordingID: UUID
    @State private var player = SpeakingAudioPlayer()
    @State private var position: TimeInterval = 0
    @State private var review = ""
    @State private var playbackProblem: String?
    @State private var editProblem: String?
    @State private var savedNotice: String?
    @State private var download: Task<Void, Never>?
    @State private var downloadProblem: String?
    @Environment(\.scenePhase) private var scene
    @Environment(\.managedWorkspace) private var managedWorkspace

    private var recording: ArticleRecording? { store.state.articles.recordings.first { $0.id == recordingID } }

    var body: some View {
        Group {
            if let recording {
                MolaScreen(title: "朗读回听", subtitle: "\(recording.article.title) · \(recording.scopeTitle)", section: .articles) {
                    MolaCard {
                        Label(recording.completion.title, systemImage: recording.completion == .completed ? "checkmark.circle" : "waveform")
                            .font(.headline)
                        Text("\(SpeakingUseCases.clockText(recording.duration)) · \(recording.date.formatted(date: .abbreviated, time: .shortened))")
                            .font(.footnote).foregroundStyle(MolaTheme.muted)
                        if let interruption = recording.interruption {
                            Text("中断原因：\(interruption.title)").font(.footnote).foregroundStyle(MolaTheme.muted)
                        }
                        playbackControls(recording)
                    }
                    ForEach(recording.article.paragraphs.filter { recording.paragraphID == nil || $0.id == recording.paragraphID }) { paragraph in
                        MolaCard {
                            Text(paragraph.text).lineSpacing(6).textSelection(.enabled)
                            DisclosureGroup("译文") { Text(paragraph.translation).font(.subheadline).padding(.top, 6) }
                        }
                    }
                    MolaCard {
                        Text("回听后自评").font(.headline)
                        Text("是否读清词尾、在合适的位置停顿？记录下一次想改善的一点。")
                            .font(.footnote).foregroundStyle(MolaTheme.muted)
                        TextEditor(text: $review).frame(minHeight: 110).accessibilityLabel("朗读自评")
                            .accessibilityIdentifier("articles.selfReview")
                        MolaSecondaryButton("保存自评") {
                            do {
                                try ArticleUseCases.saveSelfReview(review, recordingID: recording.id, in: store)
                                editProblem = nil
                                savedNotice = "自评已保存"
                            } catch { editProblem = error.localizedDescription }
                        }
                        if let savedNotice { ResourceNotice(text: savedNotice, isError: false) }
                        if let editProblem { ResourceNotice(text: editProblem, isError: true) }
                    }
                    NavigationLink {
                        ArticleDetail(store: store, article: recording.article, initialMode: .aloud, initialParagraphID: recording.paragraphID)
                    } label: {
                        MolaCard(tint: MolaTheme.pale) {
                            MolaRow("再读一次", subtitle: "保留这次录音与自评", icon: "mic")
                        }
                    }.buttonStyle(.plain)
                    if let previousID = recording.previousRecordingID {
                        if store.state.articles.recordings.contains(where: { $0.id == previousID }) {
                            NavigationLink("回听上一版") { ArticleRecordingDetail(store: store, recordingID: previousID) }
                        } else {
                            Text("上一版记录当前不可用，本版仍可保留。")
                                .font(.footnote).foregroundStyle(MolaTheme.muted)
                        }
                    }
                }
                .task(id: recording.id) {
                    review = store.state.articles.selfReviews[recording.id]?.note ?? ""
                    load(recording)
                }
            } else {
                MolaScreen(title: "朗读记录", section: .articles) { Text("这份朗读记录已不存在。") }
            }
        }
        .task(id: player.isPlaying) {
            while player.isPlaying && !Task.isCancelled {
                position = player.position
                do { try await Task.sleep(for: .milliseconds(170)) } catch { return }
            }
            position = player.position
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main)) { notification in
            if let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
               AVAudioSession.InterruptionType(rawValue: raw) == .began { player.pause() }
        }
        .onChange(of: scene) { _, phase in
            if phase == .background { player.pause(); download?.cancel() }
        }
        .onChange(of: store.replacementCount) { _, _ in
            player.close()
            download?.cancel()
            if let recording { load(recording) }
        }
        .onDisappear { player.close(); download?.cancel() }
    }

    @ViewBuilder private func playbackControls(_ recording: ArticleRecording) -> some View {
        if let (asset, client) = cloudDownload(recording) {
            if download != nil {
                ProgressView("正在下载录音")
            } else {
                MolaSecondaryButton(downloadProblem == nil ? "下载云端录音" : "重试下载录音", icon: "arrow.down.circle") {
                    downloadRecording(recording, asset: asset, client: client)
                }.accessibilityIdentifier("articles.downloadRecording")
            }
            if let downloadProblem { ResourceNotice(text: downloadProblem, isError: true) }
        } else if let playbackProblem {
            Text(playbackProblem).font(.footnote).foregroundStyle(MolaTheme.muted)
        } else if player.duration > 0 {
            Slider(value: Binding(get: { min(position, player.duration) }, set: {
                position = $0
                player.seek(to: $0)
            }), in: 0...player.duration).accessibilityLabel("朗读回放进度")
            MolaButton(player.isPlaying ? "暂停回听" : "播放录音", icon: player.isPlaying ? "pause.fill" : "play.fill") {
                do { try player.toggle() }
                catch { playbackProblem = error.localizedDescription }
            }.accessibilityIdentifier("articles.playRecording")
        }
    }

    private func load(_ recording: ArticleRecording) {
        player.close()
        position = 0
        do {
            try player.load(ArticleMediaStore(mediaDirectory: store.mediaDirectory).playbackURL(for: recording))
            playbackProblem = nil
        } catch {
            playbackProblem = ManagedMedia.cloudDeleted(ManagedMedia.articleRecording(recording), in: store)
                ? "云端原件已删除，本机也没有可回听的录音。"
                : (store.state.articles.omittedRecordingIDs.contains(recording.id)
                   ? "这份记录未包含本机录音，朗读记录与自评仍可查看。" : error.localizedDescription)
        }
    }

    private func cloudDownload(_ recording: ArticleRecording) -> (ManagedMedia.Attachment, ManagedClient)? {
        guard managedWorkspace?.selectedStore === store, let client = managedWorkspace?.accountClient else { return nil }
        let asset = ManagedMedia.articleRecording(recording)
        guard ManagedMedia.cloudReady(asset, in: store), !ManagedMedia.localExists(asset, in: store) else { return nil }
        return (asset, client)
    }

    private func downloadRecording(_ recording: ArticleRecording, asset: ManagedMedia.Attachment, client: ManagedClient) {
        guard download == nil else { return }
        downloadProblem = nil
        download = Task {
            defer { download = nil }
            do {
                try await ManagedMedia.download(asset, client: client, store: store)
                try Task.checkCancellation()
                load(recording)
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled {
                    downloadProblem = error.localizedDescription
                    if (error as? ManagedError)?.status == 410 { managedWorkspace?.requestSync(pull: true) }
                }
            }
        }
    }
}

struct ArticleActivityDetail: View {
    let store: StudyStore
    let activity: StudyActivity

    var body: some View {
        if activity.kind == .articleAloud {
            ArticleRecordingDetail(store: store, recordingID: activity.id)
        } else if let progress = store.state.articles.progress.first(where: { $0.id == activity.id }) {
            ArticleDetail(store: store, article: progress.article)
        } else if let reread = store.state.articles.rereads.first(where: { $0.id == activity.id }) {
            ArticleDetail(store: store, article: reread.article, rereadID: reread.id)
        } else {
            MolaScreen(title: "文章学习记录", section: .articles) { Text("这份文章学习记录已不存在。") }
        }
    }
}
