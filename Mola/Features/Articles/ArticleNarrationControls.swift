import SwiftUI

struct ArticleNarrationControls: View {
    let article: ArticleContent
    let paragraphID: String?
    var enabled = true
    @State private var audio = ArticleNarrationPlayer.shared
    @State private var accent: VocabularyAccent = .british
    @State private var requestIssue: String?

    var body: some View {
        MolaCard {
            Text("示范朗读 · Kokoro 合成").font(.subheadline.weight(.semibold))
            HStack(spacing: 12) {
                ForEach(VocabularyAccent.allCases) { option in
                    Button {
                        audio.stop()
                        requestIssue = nil
                        accent = option
                    } label: {
                        Label(option.label, systemImage: accent == option ? "checkmark.circle.fill" : "circle")
                    }
                    .buttonStyle(.bordered)
                    .tint(accent == option ? MolaTheme.brand : MolaTheme.muted)
                    .accessibilityIdentifier("articles.narration.accent.\(option.rawValue)")
                    .accessibilityValue(accent == option ? "已选择" : "未选择")
                    .disabled(!enabled)
                }
            }
            HStack(spacing: 12) {
                Button("播放整篇", systemImage: "play.circle") { play(paragraphID: nil) }
                    .accessibilityIdentifier("articles.narration.full")
                if let paragraphID {
                    Button("播放当前段", systemImage: "text.alignleft") { play(paragraphID: paragraphID) }
                        .accessibilityIdentifier("articles.narration.paragraph")
                }
            }
            .font(.subheadline.weight(.semibold))
            .disabled(!enabled)
            if audio.phase != .idle {
                HStack(spacing: 20) {
                    Button(audio.phase == .paused ? "继续示范" : "暂停示范",
                           systemImage: audio.phase == .paused ? "play.fill" : "pause.fill") {
                        audio.pauseOrResume()
                    }.accessibilityIdentifier("articles.narration.pauseResume")
                    Button("停止", systemImage: "stop.fill") { audio.stop() }
                        .accessibilityIdentifier("articles.narration.stop")
                }.font(.subheadline).disabled(!enabled)
                ProgressView(value: min(audio.position, audio.duration), total: max(0.01, audio.duration))
                    .accessibilityLabel("示范进度")
                    .accessibilityIdentifier("articles.narration.progress")
                Text("\(SpeakingUseCases.clockText(audio.position)) / \(SpeakingUseCases.clockText(audio.duration))")
                    .font(.caption.monospacedDigit()).foregroundStyle(MolaTheme.muted)
                    .accessibilityIdentifier("articles.narration.time")
            }
            Text(status)
                .font(.caption).foregroundStyle(MolaTheme.muted)
                .accessibilityIdentifier("articles.narration.status")
                .accessibilityValue(audio.statusValue)
            if let problem = requestIssue ?? audio.issue {
                ResourceNotice(text: problem, isError: true)
                    .accessibilityIdentifier("articles.narration.error")
            }
        }
        .onChange(of: paragraphID) { _, _ in audio.stop(); requestIssue = nil }
        .onChange(of: enabled) { _, allowed in if !allowed { audio.stop() } }
        .onDisappear { audio.stop() }
    }

    private var status: String {
        guard enabled else { return "录音准备、录制或保存中，示范已停止。" }
        guard let key = audio.activeKey else { return "可听整篇，也可选择一段后跟读。" }
        let scope = key.paragraphID.flatMap { id in article.paragraphs.firstIndex { $0.id == id } }
            .map { "第 \($0 + 1) 段" } ?? "整篇"
        let phase = audio.phase == .paused ? "已暂停" : "正在播放"
        return "\(phase) · \(key.accent.label) · \(scope)"
    }

    private func play(paragraphID: String?) {
        guard enabled else { return }
        requestIssue = nil
        do { audio.play(try ArticleNarrationRequest.make(article: article, paragraphID: paragraphID, accent: accent)) }
        catch { audio.stop(); requestIssue = error.localizedDescription }
    }
}
