import AVFoundation
import Observation
import SwiftUI

struct AudioWorkbenchView: View {
    let store: StudyStore
    let resource: PersonalResource

    private enum Workspace: String, Hashable {
        case transcript, timeline, history
    }

    @Environment(\.scenePhase) private var scene
    @State private var player = ResourceAudioPlayback()
    @State private var workspace = Workspace.transcript
    @State private var baseID: UUID?
    @State private var transcript = ""
    @State private var segments: [ResourceTimeRange] = []
    @State private var rangedText = ""
    @State private var start = ""
    @State private var end = ""
    @State private var repeatSlice = false
    @State private var loaded = false
    @State private var loadingIssue: String?
    @State private var issue: String?
    @State private var notice: String?

    var body: some View {
        MolaScreen(title: "音频转录工作台", subtitle: "\(resource.title) · 原件 v\(resource.version)", section: .resources) {
            audioStatus
            playerCard
            Picker("编辑工作区", selection: $workspace) {
                Text("转录稿").tag(Workspace.transcript)
                Text("时间轴").tag(Workspace.timeline)
                Text("修订历史").tag(Workspace.history)
            }
            .pickerStyle(.segmented)

            switch workspace {
            case .transcript: transcriptEditor
            case .timeline: timelineEditor
            case .history: revisionsList
            }

            if let loadingIssue { ResourceNotice(text: loadingIssue, isError: true) }
            if let notice { ResourceNotice(text: notice) }
            if let issue { ResourceNotice(text: issue, isError: true) }

            if workspace != .history {
                MolaButton("保存转录修订", icon: "square.and.pencil", action: save)
                    .disabled(!loaded || (transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && segments.isEmpty))
            }
            DisclosureGroup("来源与原始文件") {
                VStack(spacing: 10) {
                    ResourceSourceCard(source: resource.source, title: "录音来源")
                    if let source = resource.transcriptSource {
                        ResourceSourceCard(source: source, title: "原始稿件来源")
                    }
                }
                .padding(.top, 10)
            }
            .font(.subheadline)
            .tint(MolaTheme.ink)
        }
        .task(id: resource.id) { await load() }
        .onDisappear { player.stop() }
        .onChange(of: scene) { _, phase in if phase != .active { player.pause() } }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { notification in
            if let value = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
               value == AVAudioSession.InterruptionType.began.rawValue {
                player.pause()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { notification in
            if let value = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
               value == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                player.pause()
            }
        }
    }

    private var revisions: [ResourceTranscriptRevision] {
        store.state.resources.transcripts.filter { $0.resourceID == resource.id }
    }

    private var audioStatus: some View {
        HStack(alignment: .top, spacing: 8) {
            let status = player.hasAudio ? "原件可播放" : (loaded ? "原件暂不可播放" : "原件待加载")
            ResourceMetric(value: status, title: resourceBytes(resource.byteCount))
            ResourceMetric(value: revisions.isEmpty && resource.transcriptOriginal == nil ? "待整理转录" : "转录待校对",
                           title: "\(revisions.count) 次文字修订")
        }
    }

    private var playerCard: some View {
        MolaCard(tint: MolaTheme.pale) {
            HStack(spacing: 12) {
                Button {
                    do { try player.toggle(); issue = nil }
                    catch { issue = error.localizedDescription }
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.body.weight(.semibold))
                        .frame(width: 46, height: 46)
                        .foregroundStyle(MolaTheme.brand)
                        .background(MolaTheme.lime, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(!player.hasAudio)
                .accessibilityLabel(player.isPlaying ? "暂停原件" : "播放原件")
                VStack(alignment: .leading, spacing: 4) {
                    Text(resource.title).font(.headline)
                    Text("完整音频 · 本机原件").font(.caption).foregroundStyle(MolaTheme.muted)
                }
                Spacer(minLength: 0)
            }
            Slider(value: Binding(get: { player.position }, set: { player.seek($0) }), in: 0 ... max(0.01, player.duration))
                .tint(MolaTheme.brand)
                .disabled(!player.hasAudio)
                .accessibilityLabel("音频播放进度")
                .accessibilityValue(playTime)
            HStack {
                Text(playTime)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(MolaTheme.muted)
                Spacer()
                Menu {
                    Picker("播放速度", selection: $player.speed) {
                        Text("0.75×").tag(Float(0.75))
                        Text("1.0×").tag(Float(1))
                        Text("1.25×").tag(Float(1.25))
                    }
                } label: {
                    MolaMenuChipLabel(title: player.speed.formatted() + "×")
                }
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .accessibilityLabel("播放速度")
                .accessibilityValue(player.speed.formatted() + " 倍")
                .disabled(!player.hasAudio)
            }
        }
    }

    private var playTime: String {
        "\(resourceDuration(Int64(player.position * 1_000))) / \(resourceDuration(resource.audio?.durationMs ?? 0))"
    }

    private var transcriptEditor: some View {
        MolaCard {
            Text("转录稿").font(.headline).accessibilityAddTraits(.isHeader)
            if loaded {
                TextEditor(text: Binding(
                    get: { transcript },
                    set: { text in
                        if text != transcript && !segments.isEmpty {
                            segments = []
                            notice = "文字已更改，请重新标注这版稿件的时间段。"
                        }
                        transcript = text
                    }
                ))
                .scrollContentBackground(.hidden)
                .frame(minHeight: 130)
                .padding(4)
                .background(MolaTheme.background, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityLabel("编辑转录稿")
                Text("可从原始稿件开始，按实际录音核对文字。每次保存都会新增一份修订。")
                    .font(.footnote).foregroundStyle(MolaTheme.muted)
            } else {
                ProgressView("正在读取稿件")
            }
        }
    }

    private var timelineEditor: some View {
        Group {
            MolaCard {
                Text("本次修订的时间段").font(.headline).accessibilityAddTraits(.isHeader)
                Toggle("循环回听片段", isOn: $repeatSlice).tint(MolaTheme.brand)
                if segments.isEmpty {
                    Text("选择音轨上的起止时间，标注这一句的文本。")
                        .font(.footnote).foregroundStyle(MolaTheme.muted)
                }
                ForEach(segments) { segment in
                    Divider()
                    segmentRow(segment, canRemove: true)
                }
            }
            MolaCard(tint: MolaTheme.pale) {
                Text("添加时间段").font(.headline)
                timeField("起始秒数", text: $start)
                timeField("结束秒数", text: $end)
                TextField("片段文字", text: $rangedText, axis: .vertical)
                    .lineLimit(2 ... 4)
                    .textFieldStyle(.roundedBorder)
                MolaSecondaryButton("添加到本次修订", icon: "plus", action: addSegment)
            }
        }
    }

    private var revisionsList: some View {
        Group {
            if revisions.isEmpty {
                ResourceNotice(text: "保存转录稿后，可在这里查看历史文字与时间段。")
            }
            ForEach(Array(revisions.reversed())) { revision in
                MolaCard {
                    DisclosureGroup {
                        if !revision.text.isEmpty {
                            Text(revision.text).font(.subheadline).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 8)
                        }
                        ForEach(revision.segments) { segment in
                            Divider()
                            segmentRow(segment, canRemove: false)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(revision.savedAt.formatted(date: .abbreviated, time: .shortened)).font(.headline)
                            Text("\(revision.segments.count) 个时间段 · \(revision.id == revisions.last?.id ? "当前版本" : "旧版本")")
                                .font(.footnote).foregroundStyle(MolaTheme.muted)
                        }
                    }
                    .tint(MolaTheme.ink)
                }
            }
        }
    }

    private func timeField(_ label: String, text: Binding<String>) -> some View {
        HStack {
            TextField(label, text: text).textFieldStyle(.roundedBorder).keyboardType(.decimalPad)
            Button("取当前位置") { text.wrappedValue = String(format: "%.3f", player.position) }
                .font(.footnote.weight(.semibold))
                .tint(MolaTheme.ink)
                .frame(minHeight: 44)
                .disabled(!player.hasAudio)
                .accessibilityLabel("用当前位置填入\(label)")
        }
    }

    private func segmentRow(_ segment: ResourceTimeRange, canRemove: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(timeLabel(segment.startMs))–\(timeLabel(segment.endMs))")
                .font(.caption.monospacedDigit()).foregroundStyle(MolaTheme.muted)
            Text(segment.text).font(.subheadline)
            HStack {
                Button {
                    do { try player.play(segment, repeatSlice: repeatSlice); issue = nil }
                    catch { issue = error.localizedDescription }
                } label: {
                    Label("回听", systemImage: "play.circle")
                        .frame(minHeight: 44)
                }
                .tint(MolaTheme.ink)
                .disabled(!player.hasAudio)
                if canRemove {
                    Spacer(minLength: 8)
                    Button(role: .destructive) {
                        segments.removeAll { $0.id == segment.id }
                    } label: {
                        Label("移除", systemImage: "minus.circle").frame(minHeight: 44)
                    }
                }
            }
            .font(.footnote.weight(.semibold))
        }
    }

    private func load() async {
        guard !loaded else { return }
        let directory = store.mediaDirectory
        if let original = resource.original {
            do {
                let url = try ResourceFiles.originalURL(original, in: resource, mediaDirectory: directory)
                try player.load(url)
            } catch {
                loadingIssue = ResourceFailure.missingMedia.localizedDescription
            }
        }
        if let last = revisions.last {
            baseID = last.id
            transcript = last.text
            segments = last.segments
        } else if resource.transcriptOriginal != nil {
            do {
                transcript = try await performResourceIO {
                    try ResourceFiles.text(for: resource, mediaDirectory: directory, transcript: true)
                }
            } catch is CancellationError {
                return
            } catch {
                loadingIssue = "读取原始稿件失败。\(error.localizedDescription)"
            }
        }
        loaded = true
    }

    private func addSegment() {
        guard let audio = resource.audio, let start = parseTime(start), let end = parseTime(end) else {
            issue = ResourceFailure.invalidTimeRange.localizedDescription
            return
        }
        let range = ResourceTimeRange(startMs: start, endMs: end, text: rangedText)
        let updated = (segments + [range]).sorted { $0.startMs < $1.startMs }
        do {
            try ResourceTranscriptRevision.validate(updated, durationMs: audio.durationMs)
            segments = updated
            rangedText = ""
            self.start = ""
            self.end = ""
            issue = nil
        } catch {
            issue = error.localizedDescription
        }
    }

    private func save() {
        do {
            let revision = try ResourceUseCases.saveTranscript(for: resource.id, basedOn: baseID, text: transcript,
                                                               segments: segments, in: store)
            baseID = revision.id
            segments = revision.segments
            notice = "转录修订已保存。"
            issue = nil
        } catch {
            issue = error.localizedDescription
        }
    }

    private func parseTime(_ text: String) -> Int64? {
        let decimal = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let seconds = Double(decimal), seconds.isFinite, (0 ... 86_400).contains(seconds) else {
            return nil
        }
        return Int64((seconds * 1_000).rounded())
    }

    private func timeLabel(_ ms: Int64) -> String {
        "\(resourceDuration(ms)).\(String(format: "%03lld", ms % 1_000))"
    }
}

@MainActor
@Observable
private final class ResourceAudioPlayback {
    private(set) var player: AVAudioPlayer?
    private(set) var position = 0.0
    private(set) var duration = 0.0
    private(set) var isPlaying = false
    var speed: Float = 1 {
        didSet { player?.rate = speed }
    }

    @ObservationIgnored private var tracking: Task<Void, Never>?
    @ObservationIgnored private var slice: ResourceTimeRange?
    @ObservationIgnored private var looping = false
    @ObservationIgnored private var activatedSession = false

    var hasAudio: Bool { player != nil }

    func load(_ url: URL) throws {
        let audio = try AVAudioPlayer(contentsOf: url)
        guard audio.duration.isFinite, audio.duration > 0, audio.prepareToPlay() else {
            throw ResourceFailure.invalidAudio
        }
        audio.enableRate = true
        audio.rate = speed
        player = audio
        duration = audio.duration
    }

    func toggle() throws {
        if isPlaying {
            pause()
        } else {
            slice = nil
            if position >= duration { seek(0) }
            try start()
        }
    }

    func play(_ segment: ResourceTimeRange, repeatSlice: Bool) throws {
        let limit = Int64((duration * 1_000).rounded(.up))
        guard segment.startMs < limit, segment.endMs <= limit + 25 else {
            throw ResourceFailure.invalidTimeRange
        }
        seek(Double(segment.startMs) / 1_000)
        slice = segment
        looping = repeatSlice
        try start()
    }

    func seek(_ value: Double) {
        slice = nil
        position = min(max(0, value), duration)
        player?.currentTime = position
    }

    func pause() {
        tracking?.cancel()
        tracking = nil
        player?.pause()
        isPlaying = false
        deactivate()
    }

    func stop() {
        pause()
        player?.stop()
        seek(0)
    }

    private func start() throws {
        guard let player else { throw ResourceFailure.missingMedia }
        if !activatedSession {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
            activatedSession = true
        }
        guard player.play() else {
            deactivate()
            throw ResourceFailure.invalidAudio
        }
        isPlaying = true
        tracking?.cancel()
        tracking = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(45)) }
                catch { return }
                guard let self, updatePosition() else { return }
            }
        }
    }

    private func updatePosition() -> Bool {
        guard let player else { return false }
        if let slice, player.currentTime >= Double(slice.endMs) / 1_000 || !player.isPlaying {
            if looping {
                player.currentTime = Double(slice.startMs) / 1_000
                if !player.isPlaying, !player.play() { pause(); return false }
                position = player.currentTime
                return true
            }
            position = min(Double(slice.endMs) / 1_000, duration)
            player.currentTime = position
            self.slice = nil
            pause()
            return false
        }
        if !player.isPlaying {
            position = duration
            pause()
            return false
        }
        position = player.currentTime
        return true
    }

    private func deactivate() {
        guard activatedSession else { return }
        activatedSession = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
