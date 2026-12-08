import SwiftUI

struct ReadingTestView: View {
    let store: StudyStore
    let runID: UUID

    @Environment(\.scenePhase) private var scene
    @State private var remaining: TimeInterval?
    @State private var clockInterrupted = false
    @State private var confirmsSubmit = false
    @State private var showsMarkers = false
    @State private var jumpTarget: Int?
    @State private var error: String?

    var body: some View {
        Group {
            if let run {
                activeTest(run)
            } else if let attempt = store.state.reading.attempts.first(where: { $0.id == runID }) {
                ReadingResultsView(store: store, attempt: attempt)
            } else {
                MolaScreen(title: "阅读作答", section: .reading) {
                    ResourceNotice(text: "这场测试已不可用。可回到阅读题组查看记录。")
                }
            }
        }
        .task(id: run?.id) { await trackClock() }
        .onChange(of: scene) { previous, current in
            if current == .active { settleDeadline() }
            if previous == .active, current != .active { saveCheckpoint() }
        }
        .onDisappear { saveCheckpoint() }
    }

    private var run: ReadingRun? {
        guard let run = store.state.reading.activeRun, run.id == runID else { return nil }
        return run
    }

    private func activeTest(_ run: ReadingRun) -> some View {
        VStack(spacing: 0) {
            header(for: run)
            ZStack {
                passage(run)
                    .opacity(run.panel == .passage ? 1 : 0)
                    .allowsHitTesting(run.panel == .passage)
                    .accessibilityHidden(run.panel != .passage)
                ScrollViewReader { scroll in
                    questions(run)
                        .onChange(of: jumpTarget) { _, index in
                            guard let index else { return }
                            scroll.scrollTo(index, anchor: .top)
                            jumpTarget = nil
                        }
                }
                .opacity(run.panel == .questions ? 1 : 0)
                .allowsHitTesting(run.panel == .questions)
                .accessibilityHidden(run.panel != .questions)
            }
            if remaining == 0 || confirmsSubmit || error != nil { footer(for: run) }
        }
        .molaPageBackground()
        .navigationTitle("阅读作答")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                clock(remaining ?? run.remaining(at: .now))
                    .labelStyle(.titleAndIcon)
                    .font(.subheadline.weight(.semibold))
            }
        }
        .sheet(isPresented: $showsMarkers) {
            ReadingMarkerEditor(store: store, runID: runID)
        }
    }

    private func header(for run: ReadingRun) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                panels(run)
                progress(run)
            }
            VStack(alignment: .leading, spacing: 4) {
                panels(run)
                progress(run)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
    }

    private func panels(_ run: ReadingRun) -> some View {
        HStack(spacing: 3) {
            ForEach(ReadingPanel.allCases) { panel in
                Button { selectPanel(panel) } label: {
                    Text(panel.title)
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(run.panel == panel ? MolaTheme.ink : MolaTheme.muted)
                        .background(run.panel == panel ? MolaTheme.surface : .clear,
                                    in: RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(run.panel == panel ? .isSelected : [])
                .accessibilityIdentifier("reading.panel.\(panel.rawValue)")
            }
        }
        .padding(3)
        .background(MolaTheme.blue, in: RoundedRectangle(cornerRadius: 12))
    }

    private func progress(_ run: ReadingRun) -> some View {
        Menu {
            ForEach(run.set.questions.indices, id: \.self) { index in
                let question = run.set.questions[index]
                let number = question.item.displayNumber(fallback: index + 1)
                let answered = run.draftAnswers[question.id]?.hasContent == true
                Button("第 \(number) 题 · \(answered ? "已答" : "未答")") { selectQuestion(index) }
                    .accessibilityIdentifier("reading.jump.\(question.id)")
            }
            Divider()
            Button("提交阅读答案") { confirmsSubmit = true }
        } label: {
            MolaMenuChipLabel(title: "已答 \(run.answeredCount)/\(run.set.questions.count)")
                .monospacedDigit()
        }
        .buttonStyle(.plain)
        .disabled(remaining == 0)
        .accessibilityIdentifier("reading.progress")
        .accessibilityHint("查看作答情况，跳转到题目或交卷")
    }

    private func clock(_ seconds: TimeInterval) -> some View {
        let whole = Int(seconds.rounded(.up))
        return Label(readingClock(whole), systemImage: "timer")
            .foregroundStyle(whole <= 30 ? MolaTheme.error : MolaTheme.brand)
            .monospacedDigit()
            .accessibilityLabel("剩余 \(whole) 秒")
            .accessibilityIdentifier("reading.clock")
    }

    private func passage(_ run: ReadingRun) -> some View {
        let references = run.set.referencedParagraphs
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 19) {
                HStack(alignment: .top, spacing: 8) {
                    Text(run.set.title)
                        .font(.system(.title2, design: .serif, weight: .semibold))
                        .foregroundStyle(MolaTheme.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                    Button { showsMarkers = true } label: {
                        Image(systemName: "highlighter")
                            .foregroundStyle(MolaTheme.brand)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("标记原文词句")
                    .accessibilityIdentifier("reading.mark")
                }
                .id("reading-title")
                ForEach(run.set.paragraphs) { paragraph in
                    ReadingParagraphText(
                        paragraph: paragraph,
                        markers: run.markers.filter { $0.paragraphID == paragraph.id },
                        showReference: references.contains(paragraph.id)
                    )
                    .id(paragraph.id)
                }
                MolaButton("去答题", icon: "arrow.right") { selectPanel(.questions) }
                    .accessibilityIdentifier("reading.show-questions")
            }
            .scrollTargetLayout()
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
        }
        .scrollPosition(id: Binding(
            get: { self.run?.passagePosition ?? "reading-title" },
            set: { id in
                guard let current = self.run, let id, current.panel == .passage else { return }
                let position = id == "reading-title" ? nil : id
                guard position != current.passagePosition else { return }
                persist { $0.passagePosition = position }
            }
        ), anchor: .top)
    }

    private func questions(_ run: ReadingRun) -> some View {
        let items = run.set.questions
        return ScrollView {
            // These sets are short but their diagrams, tables and option lists
            // vary in height. Measure the rows before jumping to a distant one.
            VStack(alignment: .leading, spacing: 20) {
                ForEach(items.indices, id: \.self) { index in
                    let question = items[index]
                    VStack(alignment: .leading, spacing: 10) {
                        ReadingAnswerView(
                            question: question,
                            answer: Binding(
                                get: { self.run?.draftAnswers[question.id] },
                                set: { answer in persist { try $0.setAnswer(answer, questionID: question.id) } }
                            ),
                            number: question.item.displayNumber(fallback: index + 1),
                            previous: index == 0 ? nil : items[index - 1],
                            active: run.panel == .questions && !confirmsSubmit,
                            onFinishTyping: { persist { $0.rememberAnswer(for: question.id) } }
                        )
                        .disabled(remaining == 0)
                        if index < items.count - 1 { Divider().overlay(MolaTheme.line).padding(.top, 10) }
                    }
                    .id(index)
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            if !confirmsSubmit, remaining != 0 {
                MolaButton("提交阅读答案", icon: "tray.and.arrow.up") { confirmsSubmit = true }
                    .accessibilityIdentifier("reading.submit")
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollPosition(id: Binding<Int?>(
            get: { self.run?.questionIndex },
            set: { index in
                guard let current = self.run, current.panel == .questions, let index,
                      items.indices.contains(index), index != current.questionIndex else { return }
                persist { $0.questionIndex = index }
            }
        ), anchor: .top)
    }

    private func footer(for run: ReadingRun) -> some View {
        VStack(spacing: 6) {
            if let error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(MolaTheme.error)
            }
            if remaining == 0 {
                MolaButton("保存已有答案", icon: "tray.and.arrow.down") { submit() }
                    .accessibilityIdentifier("reading.submit")
            } else if confirmsSubmit {
                let empty = run.set.questions.count - run.answeredCount
                TestSubmissionConfirmation(
                    message: empty > 0 ? "还有 \(empty) 题未作答。提交后可查看当前答案与解析。" : "提交后可查看本次得分和原文证据。",
                    submit: { submit() }, resume: { confirmsSubmit = false }
                )
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .background(MolaTheme.background)
    }

    private func selectPanel(_ panel: ReadingPanel) {
        guard run?.panel != panel else { return }
        confirmsSubmit = false
        persist { run in
            if run.panel == .questions { run.rememberCurrentAnswer() }
            run.panel = panel
        }
    }

    private func selectQuestion(_ index: Int) {
        confirmsSubmit = false
        jumpTarget = index
        persist { run in
            guard run.set.questions.indices.contains(index) else { return }
            run.rememberCurrentAnswer()
            run.panel = .questions
            run.questionIndex = index
        }
    }

    private func saveCheckpoint() {
        guard run != nil else { return }
        persist { _ in }
    }

    private func settleDeadline() {
        do { try ReadingUseCases.submitIfDue(in: store) }
        catch { self.error = error.localizedDescription }
    }

    private func persist(_ edit: (inout ReadingRun) throws -> Void) {
        guard run != nil else { return }
        do {
            try ReadingUseCases.change(runID, in: store, edit)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func submit() {
        do {
            try ReadingUseCases.submit(runID, completion: clockInterrupted ? .interrupted : .submitted, in: store)
            error = nil
            showsMarkers = false
            confirmsSubmit = false
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func trackClock() async {
        guard let opening = run else { return }
        let clock = ContinuousClock()
        let start = Date()
        let monotonicDeadline = clock.now.advanced(by: .seconds(opening.remaining(at: start)))
        while !Task.isCancelled, let current = run {
            let now = Date()
            let monotonic = clock.now.duration(to: monotonicDeadline).components
            let monotonicSeconds = Double(monotonic.seconds) + Double(monotonic.attoseconds) / 1e18
            let seconds = max(0, min(monotonicSeconds, current.remaining(at: now))).rounded(.up)
            if remaining != seconds { remaining = seconds }
            if current.terminalReason(at: now) != nil || remaining == 0 {
                clockInterrupted = current.terminalReason(at: now) == nil
                remaining = 0
                submit()
                return
            }
            if scene == .active, now.timeIntervalSince(current.lastObservedAt) >= 20 {
                persist { _ in }
            }
            do { try await clock.sleep(for: .milliseconds(330)) }
            catch { return }
        }
    }
}

struct ReadingMarkerEditor: View {
    let store: StudyStore
    let runID: UUID

    @Environment(\.dismiss) private var dismiss
    @State private var phrase = ""
    @State private var searching = false
    @State private var error: String?

    var body: some View {
        MolaScreen(title: "标记原文词句", subtitle: "在全文搜索，轻点匹配的词句即可标记或移除", section: .reading) {
            MolaDirectorySearchField("输入词语或短语", text: $phrase, editing: $searching,
                                     identifier: "reading.marker.search")
                .frame(minHeight: 44)
            if !phrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let matches = paragraphs.flatMap { ReadingTextSpan.locate(phrase, in: $0) }
                if matches.isEmpty {
                    Text("原文中没有找到这段文字。").font(.subheadline).foregroundStyle(MolaTheme.muted)
                }
                ForEach(matches) { markerRow($0) }
            } else if !markers.isEmpty {
                Text("已标记").font(.headline)
                ForEach(markers) { markerRow($0) }
            }
            if let error { ResourceNotice(text: error, isError: true) }
            MolaButton("完成") { dismiss() }
        }
        .presentationDetents([.large])
    }

    private var paragraphs: [ReadingParagraph] { store.state.reading.activeRun?.set.paragraphs ?? [] }
    private var markers: [ReadingTextSpan] { store.state.reading.activeRun?.markers ?? [] }

    @ViewBuilder
    private func markerRow(_ match: ReadingTextSpan) -> some View {
        if let paragraph = paragraphs.first(where: { $0.id == match.paragraphID }),
           let range = match.range(in: paragraph) {
            let prefix = paragraph.text[..<range.lowerBound]
            let suffix = paragraph.text[range.upperBound...]
            let before = (prefix.count > 35 ? "…" : "") + String(prefix.suffix(35))
            let after = String(suffix.prefix(45)) + (suffix.count > 45 ? "…" : "")
            let marked = markers.contains(match)
            Button { toggle(match) } label: {
                HStack(spacing: 10) {
                    Image(systemName: marked ? "checkmark.circle.fill" : "circle")
                    Text("\(before)\(Text(match.excerpt).bold())\(after)")
                        .font(.body)
                        .foregroundStyle(MolaTheme.ink)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .foregroundStyle(MolaTheme.brand)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(marked ? .isSelected : [])
        }
    }

    private func toggle(_ marker: ReadingTextSpan) {
        do {
            try ReadingUseCases.change(runID, in: store) { run in
                if let index = run.markers.firstIndex(of: marker) {
                    run.markers.remove(at: index)
                } else {
                    guard run.markers.count < 100 else { throw ReadingTestError.markerLimit }
                    run.markers.append(marker)
                }
            }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

func readingClock(_ seconds: Int) -> String {
    String(format: "%d:%02d", seconds / 60, seconds % 60)
}
