import Foundation

struct WritingModelEssay: Decodable, Sendable {
    let version: Int
    let situation: String
    let instruction: String
    let context: LearningQuestionContext?
    let source: String
    let paragraphs: [String]

    var wordCount: Int { WritingInput.wordCount(paragraphs.joined(separator: " ")) }
}

enum WritingModelEssayCatalog {
    private static let entries: [String: WritingModelEssay] = {
        let bundle = Bundle.main
        let name = "MolaWritingModels"
        guard let url = bundle.url(forResource: name, withExtension: "json", subdirectory: "Resources/ContentPacks")
                ?? bundle.url(forResource: name, withExtension: "json", subdirectory: "ContentPacks")
                ?? bundle.url(forResource: name, withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([String: WritingModelEssay].self, from: data) else { return [:] }
        return entries
    }()

    static func essay(for task: WritingTask) -> WritingModelEssay? {
        guard let model = entries[task.id], model.version == task.version,
              model.situation == task.situation, model.instruction == task.instruction,
              model.context == task.context else { return nil }
        return model
    }

    static func essay(for task: WritingTask, in state: WritingState) -> WritingModelEssay? {
        guard state.timedDraft(for: task) == nil else { return nil }
        return essay(for: task)
    }
}

extension WritingState {
    func timedDraft(for task: WritingTask) -> WritingDraft? {
        drafts.first { !$0.isRevision && $0.task.id == task.id }
    }
}
