import SwiftUI

extension View {
    /// Keeps lines short enough to read on wide windows; everything in the detail pane shares the same edges.
    func readingColumn() -> some View {
        frame(maxWidth: 720, alignment: .leading)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
    }
}
