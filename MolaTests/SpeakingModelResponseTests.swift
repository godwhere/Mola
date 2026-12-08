import Testing
@testable import Mola

@MainActor
struct SpeakingModelResponseTests {
    @Test func everySpeakingTaskHasAnAnswerForEachDisplayedQuestion() throws {
        let tasks = SpeakingCatalog.shortTasks + SpeakingCatalog.part1Tasks
            + SpeakingCatalog.part2Tasks + SpeakingCatalog.part3Tasks
        #expect(tasks.count == 565)
        for task in tasks {
            let response = try #require(SpeakingModelResponseCatalog.response(for: task.cue), "\(task.id)")
            let expected = task.kind.isQuestionSet ? task.cue.points : [task.cue.prompt]
            #expect(response.sections.map(\.question) == expected, "\(task.id)")
            #expect(!response.source.isEmpty, "\(task.id)")
            let minimumWords = task.kind == .part2 ? 115 : 8
            for section in response.sections {
                #expect(section.answer.split { $0.isWhitespace }.count >= minimumWords, "\(task.id)")
            }
            #expect(response.followUpSections?.map(\.question) == task.cue.followUpQuestions?.map(\.prompt), "\(task.id)")
            for section in response.followUpSections ?? [] {
                #expect(section.answer.split { $0.isWhitespace }.count >= 25, "\(task.id)")
            }
        }
    }

    @Test func savedRecordingsOnlyUseAnswersForTheirOwnVersionAndQuestionOrder() throws {
        let task = try #require(SpeakingCatalog.part1Tasks.first)
        let cue = task.cue
        let newer = SpeakingCue(id: cue.id, version: cue.version + 1, title: cue.title,
                                prompt: cue.prompt, points: cue.points)
        let reordered = SpeakingCue(id: cue.id, version: cue.version, title: cue.title,
                                    prompt: cue.prompt, points: Array(cue.points.reversed()))
        let extended = SpeakingCue(id: cue.id, version: cue.version, title: cue.title,
                                   prompt: cue.prompt, points: cue.points + ["What would you change?"])
        #expect(SpeakingModelResponseCatalog.response(for: newer) == nil)
        #expect(SpeakingModelResponseCatalog.response(for: reordered) == nil)
        #expect(SpeakingModelResponseCatalog.response(for: extended) == nil)
    }

    @Test func aRecordingWithOlderPromptsKeepsItsFormalAnswers() throws {
        var cue = try #require(SpeakingCatalog.part3Tasks.first { !($0.cue.followUpQuestions ?? []).isEmpty }).cue
        let formal = cue.points
        cue.followUpQuestions = nil
        let response = try #require(SpeakingModelResponseCatalog.response(for: cue))
        #expect(response.sections.map(\.question) == formal)
        #expect(response.followUpSections == nil)
    }
}
