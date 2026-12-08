import SwiftUI

struct VocabularyHome: View {
    let store: StudyStore
    var allowExtraNew = true
    var initialSessionID: UUID?

    @State private var sessionID: UUID?
    @State private var legacyRunID: UUID?
    @State private var didOpen = false
    @State private var showsSettings = false
    @State private var issue: String?
    @State private var audio = VocabularyAudioPlayer()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.managedWorkspace) private var managed
    @Environment(\.dismiss) private var dismiss

    private var session: VocabularyDailySession? { store.state.vocabulary.sessions.first { $0.id == sessionID } }

    var body: some View {
        Group {
            if let legacyRunID {
                VocabularySession(store: store, runID: legacyRunID)
            } else if let session, session.completedAt == nil, let card = session.currentCard {
                learning(session, card: card)
            } else {
                completion(session)
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("学习设置", systemImage: "slider.horizontal.3") { audio.stop(); showsSettings = true }
                    .accessibilityIdentifier("vocabulary.settings")
            }
        }
        .sheet(isPresented: $showsSettings, onDismiss: { if sessionID == nil { open() } }) {
            VocabularySettingsView(store: store)
        }
        .task {
            guard !didOpen else { return }
            didOpen = true
            if let initialSessionID, store.state.vocabulary.sessions.contains(where: { $0.id == initialSessionID }) {
                sessionID = initialSessionID
            } else if let initialSessionID, store.state.vocabulary.runs.contains(where: { $0.id == initialSessionID }) {
                legacyRunID = initialSessionID
            } else {
                open()
            }
        }
        .onDisappear { audio.stop() }
        .onChange(of: session?.currentCard?.id) { _, _ in audio.stop() }
        .onChange(of: session?.currentCard?.usageID) { _, _ in audio.stop() }
        .onChange(of: session?.currentCard?.entry) { _, _ in audio.stop() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { audio.stop() } }
    }

    private func learning(_ session: VocabularyDailySession, card: VocabularyStudyCard) -> some View {
        MolaScreen(title: card.phase == .study ? "认识新词" : "回想这个用法",
                   subtitle: card.isNew ? "理解词义和例句，再用新语境检查一次。" : "先自己回忆，再核对答案。", section: .vocabulary) {
            VStack(alignment: .leading, spacing: 7) {
                ProgressView(value: Double(session.cursor), total: Double(session.cards.count)).tint(MolaTheme.brand)
                Text("本轮 \(session.cursor + 1) / \(session.cards.count)")
                    .font(.footnote).foregroundStyle(MolaTheme.muted)
            }
            if card.phase == .recall {
                recall(session, card: card)
            } else {
                VocabularyWordDetail(entry: card.entry, usageID: card.usageID,
                                     preferredAccent: store.state.vocabulary.settings.preferredAccent,
                                     playingKey: audio.playingKey,
                                     loadingKey: audio.loadingKey,
                                     onUsage: { usage in
                                         audio.stop()
                                         perform { try VocabularyUseCases.changeUsage(usage, sessionID: session.id, cardID: card.id, in: store) }
                                     },
                                     onSpeak: { accent, kind in speak(card.entry, usageID: card.usageID, accent: accent, kind: kind) },
                                     usageBookmark: { usage in
                                         let saved = FavoriteUseCases.contains(.usage(entryID: card.entry.id, usageID: usage.id), in: store)
                                         return VocabularyBookmarkButton(saved: saved, title: "用法", identifier: "vocabulary.practice.favoriteUsage") {
                                             perform { try FavoriteUseCases.toggle(.usage(usage, of: card.entry), in: store) }
                                         }
                                     })
                if card.phase == .study {
                    MolaButton("试着回忆一下") {
                        audio.stop()
                        perform { try VocabularyUseCases.startRecall(sessionID: session.id, cardID: card.id, in: store) }
                    }
                    .accessibilityIdentifier("vocabulary.daily.recall")
                } else {
                    feedback(session, card: card)
                }
            }
            LearningInlineIssue(error: issue ?? audio.issue)
        }
        .id(card.id)
    }

    private func recall(_ session: VocabularyDailySession, card: VocabularyStudyCard) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            MolaCard(tint: MolaTheme.pale) {
                Text(card.entry.text).font(.title.bold())
                Text("先想起词义，再看下面的新语境。").font(.subheadline).foregroundStyle(MolaTheme.muted)
            }
            if let exercise = card.entry.lexical?.exercise {
                Text(exercise.prompt).font(.headline)
                ForEach(exercise.choices) { choice in
                    Button {
                        perform { try VocabularyUseCases.selectDaily(choice.id, sessionID: session.id, cardID: card.id, in: store) }
                    } label: {
                        HStack {
                            Text(choice.text)
                            Spacer()
                            Image(systemName: card.selectedChoiceID == choice.id ? "checkmark.circle.fill" : "circle")
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(12)
                        .foregroundStyle(MolaTheme.ink)
                        .background(card.selectedChoiceID == choice.id ? MolaTheme.pale : MolaTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("vocabulary.daily.answer.\(choice.id)")
                }
                MolaButton("核对答案") {
                    perform { try VocabularyUseCases.revealDaily(sessionID: session.id, cardID: card.id, in: store) }
                }
                .disabled(card.selectedChoiceID == nil)
                .accessibilityIdentifier("vocabulary.daily.check")
                MolaSecondaryButton("没想起，看看解释") {
                    perform { try VocabularyUseCases.revealDaily(sessionID: session.id, cardID: card.id, usingHint: true, in: store) }
                }
                .accessibilityIdentifier("vocabulary.daily.hint")
            }
        }
    }

    private func feedback(_ session: VocabularyDailySession, card: VocabularyStudyCard) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            MolaCard(tint: card.isCorrect && !card.usedHint ? MolaTheme.pale : MolaTheme.peach) {
                Text(card.isCorrect && !card.usedHint ? "这次理解正确" : "这个用法还要再巩固").font(.headline)
                Text(card.entry.lexical?.exercise.explanation ?? "")
                if card.usedHint || !card.isCorrect {
                    Text("首次答案和提示已保留。本次按“忘记”安排短期重学。").font(.footnote).foregroundStyle(MolaTheme.muted)
                }
            }
            Text("揭晓前，你想起来了吗？").font(.headline)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(ReviewQuality.allCases) { quality in
                    MolaSecondaryButton(quality.label) {
                        audio.stop()
                        perform { try VocabularyUseCases.rateDaily(quality, sessionID: session.id, cardID: card.id, in: store) }
                    }
                    .accessibilityIdentifier("vocabulary.daily.rate.\(quality.rawValue)")
                }
            }
            Text("完全没想起选“忘记”；想起但费力选“困难”。猜中不代表记住。").font(.footnote).foregroundStyle(MolaTheme.muted)
        }
    }

    private func completion(_ finished: VocabularyDailySession?) -> some View {
        MolaScreen(title: finished == nil ? "词汇练习" : "这一轮完成了", subtitle: "本轮用法与回忆反馈", section: .vocabulary) {
            if !didOpen {
                ProgressView("正在打开词卡…")
            } else {
                let due = store.state.vocabulary.dueMemories(at: .now).count
                let remaining = VocabularyUseCases.remainingNew(in: store.state)
                MolaCard(tint: MolaTheme.pale) {
                    Text("当前词书").font(.headline)
                    Text("还有 \(remaining) 个新词条可练习。").font(.subheadline)
                    if due > 0 { Text("\(due) 个用法可再次回忆。").font(.footnote) }
                }
                if let finished {
                    ForEach(finished.cards) { card in
                        MolaCard {
                            HStack { Text(card.entry.text).font(.headline); Spacer(); Text(card.effectiveQuality?.label ?? "").font(.subheadline) }
                            Text(card.entry.meaning).font(.subheadline)
                            if let next = store.state.vocabulary.memories[card.entry.id]?.dueAt ?? card.nextReviewAt {
                                Text("下次复习：\(next.formatted(date: .abbreviated, time: .shortened))").font(.footnote).foregroundStyle(MolaTheme.muted)
                            }
                        }
                    }
                }
                let preview = allowExtraNew ? nil : VocabularyUseCases.dailyPreview(in: store.state, at: .now)
                let canStart = preview.map { $0.review + $0.new > 0 } ?? (due > 0 || remaining > 0)
                if canStart {
                    MolaButton("练一组词", icon: "arrow.right") { open() }.accessibilityIdentifier("vocabulary.daily.next")
                }
                if store.state.vocabulary.memories.values.contains(where: \.hasBeenIntroduced) {
                    MolaSecondaryButton("提前复习", icon: "arrow.clockwise") { open(early: true) }
                        .accessibilityIdentifier("vocabulary.daily.early")
                }
                if !allowExtraNew {
                    MolaSecondaryButton("返回每日") { dismiss() }
                }
                Text("当前词书共 \(VocabularyCatalog.entries(settings: store.state.vocabulary.settings).count) 个词条。")
                    .font(.footnote).foregroundStyle(MolaTheme.muted)
            }
            LearningInlineIssue(error: issue ?? ImportedLearningCatalog.issue)
        }
    }

    private func open(early: Bool = false) {
        audio.stop()
        if store.state.vocabulary.activeSession == nil, let old = store.state.vocabulary.activeRun {
            legacyRunID = old.id
            return
        }
        legacyRunID = nil
        perform { sessionID = try VocabularyUseCases.openDaily(in: store, allowExtraNew: allowExtraNew && !early, earlyReview: early) }
    }

    private func speak(_ entry: VocabularyEntry, usageID: String, accent: VocabularyAccent, kind: VocabularyAudioKind) {
        perform {
            do {
                let request = try VocabularyAudioRequest.make(entry: entry, usageID: usageID, accent: accent, kind: kind)
                try audio.toggle(request, remote: VocabularyRemoteDownloads.current, workspace: managed)
            } catch {
                audio.stop()
                throw error
            }
        }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action(); issue = nil }
        catch { issue = error.localizedDescription }
    }
}

struct VocabularyActivityDetail: View {
    let store: StudyStore
    let activity: StudyActivity

    var body: some View {
        if let session = store.state.vocabulary.sessions.first(where: { $0.id == activity.id }) {
            MolaScreen(title: "单词学习记录", subtitle: session.startedAt.formatted(date: .abbreviated, time: .shortened), section: .vocabulary) {
                ForEach(session.cards) { card in
                    MolaCard {
                        Text(card.entry.text).font(.headline)
                        Text(card.entry.meaning)
                        Text(card.entry.example).font(.subheadline)
                        Text("首次语境题：\(card.usedHint ? "使用提示" : card.isCorrect ? "正确" : "未答对") · 回忆：\(card.requestedQuality?.label ?? "未完成")")
                            .font(.footnote).foregroundStyle(MolaTheme.muted)
                        if let next = card.nextReviewAt {
                            Text("当时安排：\(next.formatted(date: .abbreviated, time: .shortened))").font(.footnote)
                        }
                        let submissions = store.state.vocabulary.reviewLog.filter { $0.cardID == card.id }.sorted {
                            $0.reviewedAt == $1.reviewedAt ? $0.id.uuidString < $1.id.uuidString : $0.reviewedAt < $1.reviewedAt
                        }
                        if submissions.count > 1 {
                            DisclosureGroup("查看 \(submissions.count) 次提交记录") {
                                Text("不同设备的提交都已保留；这张卡只按首条提交安排一次复习。").font(.footnote)
                                ForEach(submissions) { event in
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(event.reviewedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                                        Text("\(event.usedHint ? "使用提示" : event.correct ? "答对" : "未答对") · 回忆：\(event.requestedQuality.label)").font(.footnote)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        } else {
            VocabularySession(store: store, runID: activity.id)
        }
    }
}
