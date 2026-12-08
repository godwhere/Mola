import SwiftUI

struct VocabularySession: View {
    let store: StudyStore
    let runID: UUID

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.managedWorkspace) private var managed
    @State private var issue: String?
    @State private var audio = VocabularyAudioPlayer()

    private var run: VocabularyRun? { store.state.vocabulary.runs.first { $0.id == runID } }

    var body: some View {
        Group {
            if let run {
                if run.completedAt != nil {
                    result(run)
                } else if let entry = run.currentEntry {
                    MolaScreen(title: run.isRecall ? "回想这组词" : "认识新词", subtitle: run.group.title, section: .vocabulary) {
                        ProgressView(value: Double(run.cursor + 1), total: Double(2 * run.group.entries.count))
                            .tint(MolaTheme.brand)
                            .accessibilityLabel("第 \(run.cursor + 1) 步，共 \(run.group.entries.count * 2) 步")
                        if run.isRecall { recall(entry, in: run) }
                        else { study(entry) }
                        if audio.loadingKey != nil { ProgressView("正在载入发音").font(.footnote) }
                        LearningInlineIssue(error: issue ?? audio.issue)
                    }
                    .id(run.cursor)
                }
            } else {
                MolaScreen(title: "词汇学习", section: .vocabulary) {
                    LearningEmptyCard(title: "记录暂不可用", message: "可以返回学习记录查看其他词汇条目。")
                }
            }
        }
        .onDisappear { audio.stop() }
        .onChange(of: run?.cursor) { _, _ in audio.stop() }
        .onChange(of: run?.currentEntry) { _, _ in audio.stop() }
        .onChange(of: store.state.vocabulary.settings.preferredAccent) { _, _ in audio.stop() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { audio.stop() } }
    }

    private func study(_ entry: VocabularyEntry) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            MolaCard(tint: MolaTheme.pale) {
                Text(entry.text).font(.title.bold())
                Text(entry.meaning).font(.headline)
                ForEach(VocabularyAccent.allCases) { accent in audioButton(entry, accent: accent, kind: .word) }
            }
            MolaCard {
                Text(entry.example).font(.headline)
                Text(entry.translation).font(.subheadline).foregroundStyle(MolaTheme.muted)
                ForEach(VocabularyAccent.allCases) { accent in audioButton(entry, accent: accent, kind: .example) }
            }
            if let key = audio.playingKey {
                Text("正在播放 · \(key.accent.label)\(key.kind.label)")
                    .font(.footnote).foregroundStyle(MolaTheme.link)
                    .accessibilityIdentifier("vocabulary.audio.playing")
                    .accessibilityValue("\(key.kind.rawValue):\(key.accent.rawValue):\(key.entryID):\(key.usageID)")
            }
            MolaButton("记住了，继续", action: advance)
                .accessibilityIdentifier("vocabulary.advance")
        }
    }

    private func recall(_ entry: VocabularyEntry, in run: VocabularyRun) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            let firstAnswer = run.answers[entry.id]
            MolaCard(tint: MolaTheme.pale) {
                Text("这个表达是什么意思？").font(.subheadline).foregroundStyle(MolaTheme.muted)
                Text(entry.text).font(.title2.bold())
            }
            ForEach(run.choices) { option in
                let selected = (firstAnswer ?? run.selectionID) == option.id
                Button {
                    perform { try VocabularyUseCases.select(option.id, runID: run.id, in: store) }
                } label: {
                    HStack {
                        Text(option.meaning)
                        Spacer(minLength: 6)
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .accessibilityHidden(true)
                    }
                    .font(.body)
                    .foregroundStyle(MolaTheme.ink)
                    .padding(12)
                    .frame(minHeight: 44)
                    .background(selected ? MolaTheme.pale : MolaTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .disabled(firstAnswer != nil)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("vocabulary.answer.\(option.id)")
            }
            if let firstAnswer {
                MolaCard(tint: firstAnswer == entry.id ? MolaTheme.pale : MolaTheme.peach) {
                    Label(firstAnswer == entry.id ? "回想正确" : "词义是 \(entry.meaning)",
                          systemImage: firstAnswer == entry.id ? "checkmark.circle" : "lightbulb")
                        .font(.headline)
                    Text(entry.example).font(.subheadline)
                }
                MolaButton(run.entryIndex == run.group.entries.count - 1 ? "完成这组学习" : "继续", action: advance)
                    .accessibilityIdentifier("vocabulary.advance")
            } else {
                MolaButton("核对词义") { perform { try VocabularyUseCases.check(runID: run.id, in: store) } }
                    .disabled(run.selectionID == nil)
                    .accessibilityIdentifier("vocabulary.check")
            }
        }
    }

    private func result(_ run: VocabularyRun) -> some View {
        MolaScreen(title: "这组词学完了", subtitle: run.group.title, section: .vocabulary) {
            MolaCard(tint: MolaTheme.pale) {
                Label("回想对 \(run.correct) / \(run.group.entries.count) 个", systemImage: "checkmark.circle")
                    .font(.headline)
                if run.correct < run.group.entries.count {
                    Text("没想起来的词已加入复习。").font(.subheadline).foregroundStyle(MolaTheme.muted)
                }
            }
            ForEach(run.group.entries) { entry in
                MolaCard {
                    Text(entry.text).font(.headline)
                    Text(entry.meaning).font(.subheadline)
                    Text(entry.example).font(.footnote).foregroundStyle(MolaTheme.muted)
                }
            }
            MolaButton("完成本次学习") { dismiss() }
            if run.group.id == "arguments" {
                NavigationLink {
                    AnyView(WritingTestsHome(store: store))
                } label: {
                    MolaActionLabel("去做写作测试", icon: "pencil.line")
                }
                .buttonStyle(MolaActionStyle(prominent: false))
            }
        }
    }

    private func advance() {
        audio.stop()
        perform { try VocabularyUseCases.advance(runID: runID, in: store) }
    }

    private func audioButton(_ entry: VocabularyEntry, accent: VocabularyAccent, kind: VocabularyAudioKind) -> some View {
        let usageID = entry.lexical?.usages.first?.id ?? "default"
        let playing = audio.playingKey == VocabularyAudioKey(entryID: entry.id, usageID: usageID, accent: accent, kind: kind)
        return MolaSecondaryButton("\(playing ? "停止" : "听")\(accent.label)\(kind.label)", icon: playing ? "stop.fill" : "speaker.wave.2") {
            perform {
                do {
                    let request = try VocabularyAudioRequest.make(entry: entry, usageID: usageID, accent: accent, kind: kind,
                                                                  displayedText: kind == .word ? entry.text : entry.example)
                    try audio.toggle(request, remote: VocabularyRemoteDownloads.current, workspace: managed)
                } catch {
                    audio.stop()
                    throw error
                }
            }
        }
        .accessibilityIdentifier("vocabulary.legacy.audio.\(accent.rawValue).\(kind.rawValue)")
    }

    private func perform(_ action: () throws -> Void) {
        do { try action(); issue = nil }
        catch { issue = error.localizedDescription }
    }
}
