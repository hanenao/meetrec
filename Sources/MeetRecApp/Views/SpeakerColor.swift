import AppKit
import MeetRecCore
import SwiftUI

/// Colors for speaker names. The system colors are too pale for small text on a light background.
enum SpeakerColor {
    static let me = color(light: 0x0A5FD1, dark: 0x5AA9FF)
    static let others = [
        color(light: 0x1E7B34, dark: 0x4CD964),
        color(light: 0x8A3FC6, dark: 0xC98BFF),
        color(light: 0xB04A00, dark: 0xFFA53D),
        color(light: 0xC2185B, dark: 0xFF7EB0),
        color(light: 0x0B7285, dark: 0x4FD0DC),
        color(light: 0x4B4ACF, dark: 0x9C9BFF),
    ]

    private static func color(light: UInt32, dark: UInt32) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
                return NSColor(
                    srgbRed: CGFloat(rgb >> 16 & 0xFF) / 255,
                    green: CGFloat(rgb >> 8 & 0xFF) / 255,
                    blue: CGFloat(rgb & 0xFF) / 255,
                    alpha: 1
                )
            })
    }
}

extension AudioTrack {
    var color: Color { self == .microphone ? SpeakerColor.me : SpeakerColor.others[0] }
}
