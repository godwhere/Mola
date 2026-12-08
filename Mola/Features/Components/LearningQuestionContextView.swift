import SwiftUI
import UIKit

struct LearningQuestionContextView: View {
    let context: LearningQuestionContext
    @State private var showingFigure = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(context.blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case let .text(text):
                    Text(verbatim: text)
                        .font(.subheadline)
                        .lineSpacing(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                case let .table(headers, rows):
                    table(headers: headers, rows: rows)
                }
            }
            if context.imageName != nil {
                if let figure {
                    Button { showingFigure = true } label: {
                        VStack(spacing: 8) {
                            Image(uiImage: figure)
                                .resizable()
                                .scaledToFit()
                                .frame(maxHeight: 260)
                                .background(.white)
                            Label("查看大图", systemImage: "arrow.up.left.and.arrow.down.right")
                                .font(.subheadline)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("查看题目示意图大图")
                    .accessibilityIdentifier("question.context.figure")
                    .sheet(isPresented: $showingFigure) {
                        LearningFigureDetail(image: figure)
                    }
                } else {
                    ResourceNotice(text: "本题示意图未能载入，请重新安装完整版本。", isError: true)
                }
            }
        }
        .foregroundStyle(MolaTheme.ink)
    }

    private var figure: UIImage? {
        guard let url = context.rasterImageURL() else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    private func table(headers: [String], rows: [[String]]) -> some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                tableRow(headers, header: true)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    tableRow(row, header: false)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .accessibilityLabel("题目表格，可横向滚动")
    }

    private func tableRow(_ cells: [String], header: Bool) -> some View {
        GridRow(alignment: .top) {
            ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                Text(verbatim: cell)
                    .font(.subheadline.weight(header ? .semibold : .regular))
                    .frame(minWidth: 110, maxWidth: 250, alignment: .leading)
                    .padding(10)
                    .background(header ? MolaTheme.background : MolaTheme.surface)
                    .overlay(Rectangle().strokeBorder(MolaTheme.line, lineWidth: 0.5))
                    .textSelection(.enabled)
            }
        }
    }
}

private struct LearningFigureDetail: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    private var displayedZoom: CGFloat { min(5, max(1, zoom * pinch)) }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                ScrollView([.horizontal, .vertical]) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: max(1, geometry.size.width - 32) * displayedZoom)
                        .background(.white)
                        .padding(16)
                        .gesture(MagnificationGesture()
                            .updating($pinch) { value, state, _ in state = value }
                            .onEnded { value in zoom = min(5, max(1, zoom * value)) })
                        .accessibilityLabel("题目示意图，可使用缩放按钮放大并滚动查看")
                }
            }
            .molaPageBackground()
            .toolbarBackground(MolaTheme.paper, for: .bottomBar)
            .navigationTitle("题目示意图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button("缩小", systemImage: "minus.magnifyingglass") { zoom = max(1, zoom - 0.5) }
                        .disabled(zoom <= 1)
                    Spacer()
                    Button("还原") { zoom = 1 }
                    Spacer()
                    Button("放大", systemImage: "plus.magnifyingglass") { zoom = min(5, zoom + 0.5) }
                        .disabled(zoom >= 5)
                }
            }
        }
    }
}
