import SwiftUI

struct LearningSourcesView: View {
    var body: some View {
        MolaListScreen(title: "学习内容与来源", section: .resources) {
            Section("本机内容") {
                LabeledContent("导入词库", value: "\(ImportedLearningCatalog.vocabulary.count) 词条")
                LabeledContent("全部词条", value: "\(VocabularyCatalog.learningEntries.count) 条")
                LabeledContent("语法", value: "\(GrammarCatalog.lessons.count) 节 · \(GrammarCatalog.lessons.reduce(0) { $0 + $1.questions.count }) 题")
                LabeledContent("阅读", value: "\(ReadingCatalog.tests.count) 组 · \(ReadingCatalog.tests.reduce(0) { $0 + $1.questions.count }) 题")
                LabeledContent("听力测试", value: "\(LearningCatalog.listeningTests.count) 组 · \(LearningCatalog.listeningTests.reduce(0) { $0 + $1.material.questions.count }) 题")
                LabeledContent("写作 Task 1", value: "\(WritingCatalog.tasks.filter(\.isTask1).count) 题")
                LabeledContent("写作 Task 2", value: "\(WritingCatalog.tasks.filter { !$0.isTask1 }.count) 题")
                LabeledContent("口语 Part 1", value: "\(SpeakingCatalog.part1Tasks.count) 组")
                LabeledContent("口语 Part 2", value: "\(SpeakingCatalog.part2Tasks.count) 张题卡")
                LabeledContent("口语 Part 3", value: "\(SpeakingCatalog.part3Tasks.count) 组")
            }
            Section("ECDICT") {
                Text("收录 IELTS 标签词条，提供中文词典释义参考。词典采用 MIT 许可。词典原始数据没有例句的部分，由 Mola 辅助编写例句并标注来源。")
                Link("查看 ECDICT", destination: URL(string: "https://github.com/skywind3000/ECDICT")!)
            }
            Section("BandReady") {
                Text("收录英文释义、例句、语法练习、模拟题，以及部分写作范文和口语示范。原作采用 CC0-1.0，包含 AI 辅助创作。中文内容经过翻译和整理。")
                includedQuestions(from: "BandReady")
                Link("查看 BandReady 内容来源", destination: URL(string: "https://github.com/Luxshan2000/ielts-prep")!)
            }
            Section("中英词典释义") {
                Text("Open English WordNet 2025 提供分词性的英文义项。可以对应到同一词义编号时，词条同时展示 Chinese Open Wordnet 1.1 的中文释义。部分常用多义词另有 Mola 中译。")
                Link("Open English WordNet", destination: URL(string: "https://en-word.net/downloads")!)
                Link("Chinese Open Wordnet", destination: URL(string: "https://github.com/bond-lab/cow/releases/tag/v1.1")!)
            }
            Section("IELTS Insight by kedamano") {
                Text("收录下列模拟题及配套材料。按 CC BY-NC 4.0 用于个人非商业学习。Mola 适配了 Academic 题型、图示、中文解析和听力音频。")
                includedQuestions(from: "IELTS Insight by kedamano")
                Link("查看 IELTS Insight", destination: URL(string: "https://github.com/kedamano/IELTS-Insight")!)
                Link("查看内容许可", destination: URL(string: "https://github.com/kedamano/IELTS-Insight/blob/main/LICENSE-CONTENT.md")!)
            }
            Section("发音与朗读") {
                Text("单词、例句、文章和听力示范使用 Kokoro 生成。扩展词库的发音可按需下载或整书缓存，已缓存的发音和内置课程音频支持离线播放。")
                Link("查看 Kokoro", destination: URL(string: "https://huggingface.co/hexgrad/Kokoro-82M")!)
            }
            Section("Mola 自编内容") {
                Text("Mola 编写了学习短文、基础练习、部分模拟题和参考答案。写作范文和口语示范供学习参考，部分内容由 AI 辅助编写。")
                if let issue = ImportedLearningCatalog.issue { ResourceNotice(text: issue, isError: true) }
            }
        }
    }

    private func includedQuestions(from source: String) -> some View {
        DisclosureGroup("收录题目") {
            titles("阅读", ImportedLearningCatalog.reading.filter { $0.sourceName.hasPrefix(source) }.map(\.title))
            titles("听力", ImportedLearningCatalog.listening.filter { $0.material.sourceName.hasPrefix(source) }.map(\.material.title))
            titles("写作", ImportedLearningCatalog.writing.filter { $0.sourceName.hasPrefix(source) }.map {
                "\($0.taskLabel) · \($0.title)"
            })
            titles("口语", ImportedLearningCatalog.speaking.filter { $0.sourceName.hasPrefix(source) }.map {
                "\($0.kind.title) · \($0.cue.title)"
            })
        }
        .accessibilityLabel("\(source) 收录题目")
    }

    private func titles(_ subject: String, _ items: [String]) -> some View {
        DisclosureGroup("\(subject)（\(items.count)）") {
            ForEach(items.indices, id: \.self) { index in
                Text(items[index]).font(.subheadline)
            }
        }
    }
}
