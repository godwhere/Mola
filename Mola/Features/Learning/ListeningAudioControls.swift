import AVFoundation
import SwiftUI

struct ListeningAudioControls: View {
    let material: ListeningMaterial
    var title = "听一段短音频"
    var compact = false
    var strict = false
    var playbackUsed = false
    var segmentPicker = false
    var targetSegment: ListeningSegment?
    var willPlay: () throws -> Void = {}
    var willAdjust: () throws -> Void = {}
    var onPlaybackEnd: (ListeningPlaybackEnd) -> Void = { _ in }

    @Environment(\.scenePhase) private var scenePhase
    @State private var audio = ListeningAudio()
    @State private var speed: Float = 1
    @State private var loop = false
    @State private var error: String?

    var body: some View {
        Group {
            if compact { compactPlayer }
            else { playerCard }
        }
        .onDisappear {
            if strict { audio.interrupt(.leftDuringPlayback) }
            audio.stop()
        }
        .onChange(of: scenePhase) { _, value in
            if value != .active {
                if strict { audio.interrupt(.audioSession) } else { audio.pause() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: RunLoop.main)) { notice in
                if let value = notice.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                   AVAudioSession.InterruptionType(rawValue: value) == .began {
                    audio.interrupt(.audioSession)
                }
            }
    }

    private var playerCard: some View {
        MolaCard {
            VStack(alignment: .leading, spacing: 12) {
                Button(action: togglePlayback) {
                    HStack(spacing: 12) {
                        Image(systemName: playbackSymbol)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(MolaTheme.ink)
                            .frame(width: 44, height: 44)
                            .background(MolaTheme.lime, in: Circle())
                        VStack(alignment: .leading, spacing: 4) {
                            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(MolaTheme.primaryText)
                            Text(status)
                                .font(.caption).monospacedDigit()
                                .foregroundStyle(MolaTheme.muted)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(strict && (playbackUsed || audio.isPlaying))
                .accessibilityLabel(playbackLabel)
                .accessibilityValue(status)

                WaveformSnapshot(progress: audio.position / (max(1, currentDuration)))
                    .accessibilityHidden(true)

                if !strict && segmentPicker {
                    HStack {
                        Menu {
                            segmentOptions
                        } label: {
                            Label(loop ? "循环听句" : "选择句段", systemImage: "repeat")
                                .frame(minHeight: 44)
                        }
                        Spacer()
                        Menu {
                            speedOptions
                        } label: {
                            MolaMenuChipLabel(title: speed.formatted() + "×")
                        }
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .accessibilityLabel("播放速度 \(speed.formatted()) 倍")
                    }
                    .foregroundStyle(MolaTheme.link)
                    .font(.caption.weight(.semibold))
                }

                if let error {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.footnote).foregroundStyle(MolaTheme.error)
                }

                Text("Kokoro 合成音频")
                    .font(.caption2).foregroundStyle(MolaTheme.muted)
            }
        }
    }

    private var compactPlayer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button(action: togglePlayback) {
                    HStack(spacing: 11) {
                        Image(systemName: playbackSymbol)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(MolaTheme.ink)
                            .frame(width: 44, height: 44)
                            .background(MolaTheme.lime, in: Circle())
                        VStack(alignment: .leading, spacing: 5) {
                            Text(compactStatus).font(.caption.weight(.medium)).monospacedDigit()
                                .foregroundStyle(MolaTheme.ink)
                            ProgressView(value: playbackProgress).tint(MolaTheme.brand)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(strict && (playbackUsed || audio.isPlaying))
                .accessibilityLabel(playbackLabel)
                .accessibilityValue(compactStatus)
                .accessibilityHint("Kokoro 合成音频")
                .accessibilityIdentifier("listening.playback")
                if !strict && segmentPicker {
                    Menu {
                        Menu("选择句段") { segmentOptions }
                        Menu("播放速度 · \(speed.formatted())×") { speedOptions }
                    } label: {
                        Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44)
                    }
                    .foregroundStyle(MolaTheme.link).accessibilityLabel("播放设置")
                }
            }
            LearningInlineIssue(error: error)
        }
    }

    private var playbackSymbol: String {
        if audio.isPlaying { return strict ? "speaker.wave.2.fill" : "pause.fill" }
        if strict && playbackUsed { return "checkmark" }
        return "play.fill"
    }

    private var playbackLabel: String {
        if audio.isPlaying { return strict ? "音频正在播放" : "暂停音频" }
        if strict && playbackUsed { return "音频已播放" }
        return "播放音频"
    }

    private var compactStatus: String {
        if audio.isPlaying || audio.isPaused { return status }
        if strict && playbackUsed { return "已播放" }
        return (strict ? "仅播一次 · " : "播放 · ") + formatted(currentDuration)
    }

    private var playbackProgress: Double {
        if strict && playbackUsed && !audio.isPlaying { return 1 }
        return min(1, audio.position / max(1, currentDuration))
    }

    @ViewBuilder private var segmentOptions: some View {
        ForEach(material.segments.indices, id: \.self) { index in
            Button("第 \(index + 1) 句") { play(segment: material.segments[index]) }
        }
        Button(loop ? "关闭单句循环" : "开启单句循环") {
            loop.toggle()
            audio.setLooping(loop)
        }
    }

    private var speedOptions: some View {
        ForEach([Float(0.75), 1, 1.25], id: \.self) { value in
            Button(value.formatted() + "×") { setSpeed(value) }
        }
    }

    private var currentDuration: TimeInterval {
        (try? ListeningAudio.currentMaterial(material).duration) ?? material.duration
    }

    private var status: String {
        if audio.isPlaying { return "\(formatted(audio.position)) / \(formatted(audio.duration))" }
        if strict, playbackUsed { return "已使用本次播放机会" }
        if audio.isPaused { return "已暂停 · \(formatted(audio.position))" }
        if let targetSegment {
            guard let current = try? ListeningAudio.currentSegment(targetSegment, in: material) else { return "当前片段暂不可用" }
            return "\(formatted(current.start))–\(formatted(current.end))"
        }
        return "约 \(Int(currentDuration.rounded())) 秒"
    }

    private func togglePlayback() {
        if audio.isPlaying {
            audio.pause()
        } else if audio.isPaused {
            audio.resume()
        } else {
            play(segment: targetSegment)
        }
    }

    private func play(segment: ListeningSegment?) {
        do {
            try audio.play(material, segment: segment, loop: loop, rate: speed,
                           willPlay: willPlay, completion: onPlaybackEnd)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func setSpeed(_ value: Float) {
        guard value != speed else { return }
        do {
            try willAdjust()
            speed = value
            audio.setRate(value)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func formatted(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct WaveformSnapshot: View {
    let progress: Double
    private let heights: [CGFloat] = [5, 11, 18, 10, 30, 16, 23, 8, 15, 26, 11, 19, 5, 31, 17, 27, 11, 20, 31, 12, 23, 8, 17, 28, 13, 9, 20, 29, 14, 19, 9, 5]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(heights.indices, id: \.self) { index in
                Capsule()
                    .fill(Double(index) / Double(heights.count) < progress ? MolaTheme.brand : MolaTheme.lime.opacity(0.85))
                    .frame(width: 2, height: heights[index])
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 32)
    }
}
