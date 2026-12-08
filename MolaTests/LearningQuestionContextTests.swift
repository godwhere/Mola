import Foundation
import Testing
@testable import Mola

struct LearningQuestionContextTests {
    @Test func preservesLineBreaksAndParsesNumberedTableWithoutFillingAnswers() throws {
        let context = LearningQuestionContext(text: """
        原题 19–20
        Complete the table.

        | Service | Catchment |
        | --- | --- |
        | bakery | [19] ______ households |
        | school | [20] ______ dwellings |

        Keep every gap unanswered.
        """)
        #expect(context.isValid)
        #expect(context.blocks == [
            .text("原题 19–20\nComplete the table."),
            .table(headers: ["Service", "Catchment"], rows: [
                ["bakery", "[19] ______ households"], ["school", "[20] ______ dwellings"]
            ]),
            .text("Keep every gap unanswered.")
        ])
        let restored = try JSONDecoder().decode(LearningQuestionContext.self, from: JSONEncoder().encode(context))
        #expect(restored == context)
        #expect(restored.blocks == context.blocks)
    }

    @Test func escapedPipesStayInTheirCellAndMalformedRowsRemainVisible() {
        let context = LearningQuestionContext(text: "| A | B |\n| --- | --- |\n| one \\| two | three |\n| malformed |")
        #expect(context.blocks == [
            .table(headers: ["A", "B"], rows: [["one | two", "three"]]),
            .text("| malformed |")
        ])
    }

    @Test func onlySafeBundledRasterNamesCanResolve() {
        for unsafe in ["../private.png", "a/b.png", "https://example.com/image.png", "file:///tmp/a.png", "x.svg?url=x", "x.html", ".png"] {
            let context = LearningQuestionContext(text: "figure", imageName: unsafe)
            #expect(!context.isValid)
            #expect(context.rasterImageURL() == nil)
        }
        #expect(!LearningQuestionContext(text: "  \n").isValid)
        #expect(!LearningQuestionContext(text: String(repeating: "a", count: 40_001)).isValid)
        #expect(LearningQuestionContext(text: "", imageName: "br-dg-front-pack-panel-numbered.svg").isValid)
        #expect(LearningQuestionContext.isSafeImageName("writing-chart-01.png"))
    }
}
