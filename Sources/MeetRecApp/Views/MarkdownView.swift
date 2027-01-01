import MeetRecCore
import SwiftUI

/// Lays out LLM-written minutes. Compare with `.equatable()` so the text is only parsed again when it changes.
struct MarkdownView: View, Equatable {
    let markdown: String
    /// Search term to mark in the text.
    var highlight: String?
    /// Called with the source line of a task whose checkbox was clicked.
    let onToggleTask: (Int) -> Void

    nonisolated static func == (lhs: MarkdownView, rhs: MarkdownView) -> Bool {
        lhs.markdown == rhs.markdown && lhs.highlight == rhs.highlight
    }

    var body: some View {
        let blocks = MarkdownDocument.blocks(in: markdown)
        // Templates start at `###`, so sizes are relative to the largest heading in use.
        let topLevel =
            blocks.compactMap { block -> Int? in
                if case .heading(let level, _) = block.kind { return level }
                return nil
            }.min() ?? 1

        VStack(alignment: .leading, spacing: 0) {
            ForEach(blocks) { block in
                blockView(block, topLevel: topLevel)
                    .padding(.top, block.id == blocks.first?.id ? 0 : topSpacing(of: block.kind))
            }
        }
        .font(.system(size: 14))
        .lineSpacing(5)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock, topLevel: Int) -> some View {
        switch block.kind {
        case .heading(let level, let text):
            Text(inline(text))
                .font(.system(size: level == topLevel ? 18 : level == topLevel + 1 ? 15 : 14, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            Text(inline(text))
                .fixedSize(horizontal: false, vertical: true)
        case .item(let marker, let level, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                markerView(marker, text: text, line: block.line)
                    .frame(minWidth: 16, alignment: .trailing)
                Text(inline(text))
                    .foregroundStyle(marker == .task(isDone: true) ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(marker.isTask)
            }
            .padding(.leading, CGFloat(level) * 24)
        case .quote(let text):
            Text(inline(text))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 14)
                .overlay(alignment: .leading) {
                    Rectangle().fill(.quaternary).frame(width: 3)
                }
        case .code(let text):
            Text(AttributedString(text).highlighting(highlight))
                .font(.system(size: 12, design: .monospaced))
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        case .table(let header, let rows):
            Grid(alignment: .topLeading, horizontalSpacing: 20, verticalSpacing: 8) {
                tableRow(header)
                    .fontWeight(.semibold)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    Divider()
                    tableRow(row)
                }
            }
        case .rule:
            Divider()
        }
    }

    @ViewBuilder
    private func markerView(_ marker: MarkdownBlock.Marker, text: String, line: Int) -> some View {
        switch marker {
        case .bullet:
            Text("•").foregroundStyle(.secondary).accessibilityHidden(true)
        case .number(let number):
            Text("\(number).").monospacedDigit().foregroundStyle(.secondary)
        case .task(let isDone):
            Toggle(isOn: Binding(get: { isDone }, set: { _ in onToggleTask(line) })) {
                Text(inline(text))
            }
            .toggleStyle(.checkbox)
            .labelsHidden()
        }
    }

    private func tableRow(_ cells: [String]) -> some View {
        GridRow {
            ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                Text(inline(cell))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func inline(_ text: String) -> AttributedString {
        MarkdownDocument.inline(text).highlighting(highlight)
    }

    private func topSpacing(of kind: MarkdownBlock.Kind) -> CGFloat {
        switch kind {
        case .heading: return 26
        case .item: return 8
        case .rule, .table: return 20
        default: return 12
        }
    }
}

private extension MarkdownBlock.Marker {
    /// The checkbox carries the text as its label, so the text itself would be read out twice.
    var isTask: Bool {
        if case .task = self { return true }
        return false
    }
}
