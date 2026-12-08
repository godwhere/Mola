import SwiftUI

struct SpecialtyTestsHome: View {
    let store: StudyStore

    private enum Subject: String, CaseIterable, Identifiable {
        case reading, listening, writing, speaking

        var id: Self { self }

        var title: String {
            switch self {
            case .reading: "阅读测试"
            case .listening: "听力测试"
            case .writing: "写作测试"
            case .speaking: "口语测试"
            }
        }

        var description: String {
            switch self {
            case .reading: "原文、题组与证据"
            case .listening: "完整音频与逐题解析"
            case .writing: "Academic Task 1 与 Task 2"
            case .speaking: "Part 1、Part 2 与 Part 3"
            }
        }

        var section: MolaSection {
            switch self {
            case .reading: .reading
            case .listening: .listening
            case .writing: .writing
            case .speaking: .speaking
            }
        }

        var icon: String {
            switch self {
            case .reading: "book"
            case .listening: "headphones"
            case .writing: "pencil.line"
            case .speaking: "mic"
            }
        }

    }

    var body: some View {
        MolaListScreen(title: "专业测试", section: .professional, cover: "ExamsCover", subtitle: "IELTS Academic", isRoot: true) {
            if let issue = ImportedLearningCatalog.issue {
                Section { ResourceNotice(text: issue, isError: true) }
            }
            resumedTests
            Section("专项测试") {
                ForEach(Subject.allCases) { subject in
                    NavigationLink {
                        destination(subject)
                    } label: {
                        MolaRow(subject.title, subtitle: subject.description, icon: subject.icon, showsChevron: false, section: subject.section)
                    }
                    .accessibilityIdentifier("tests.\(subject.rawValue)")
                }
            }
        }
    }

    @ViewBuilder
    private var resumedTests: some View {
        let reading = store.state.reading.activeRun
        let listening = store.state.learning.activeListeningTest
        let writing = store.state.writing.activeTest
        let speaking = SpeakingCatalog.unfinishedTest(in: store.state.speaking)
        if reading != nil || listening != nil || writing != nil || speaking != nil {
            Section("未交试卷") {
                if let reading {
                    resume(.reading, title: reading.set.title) { ReadingTestView(store: store, runID: reading.id) }
                }
                if let listening {
                    resume(.listening, title: listening.material.title) { ListeningPractice(store: store, runID: listening.id) }
                }
                if let writing {
                    resume(.writing, title: writing.task.title) { WritingSession(store: store, id: writing.id) }
                }
                if let speaking {
                    resume(.speaking, title: speaking.cue.title) {
                        SpeakingHome(store: store, cue: speaking.cue, context: speaking.context)
                    }
                }
            }
        }
    }

    private func resume<Destination: View>(_ subject: Subject, title: String,
                                            @ViewBuilder destination: () -> Destination) -> some View {
        NavigationLink(destination: destination) {
            MolaRow("打开\(subject.title)", subtitle: title, icon: subject.icon, showsChevron: false)
        }
        .accessibilityIdentifier("tests.resume.\(subject.rawValue)")
    }

    @ViewBuilder
    private func destination(_ subject: Subject) -> some View {
        switch subject {
        case .reading: ReadingTestsHome(store: store)
        case .listening: ListeningTestsHome(store: store)
        case .writing: WritingTestsHome(store: store)
        case .speaking: SpeakingTestsHome(store: store)
        }
    }
}
