import AppKit
import SwiftUI

/// Renders a crisp, full-bleed macOS menu bar icon matching the main app icon's
/// 7-bar "M" waveform silhouette (without an enclosing circle, for maximum legibility at 18pt).
@MainActor
public enum MenuBarIconRenderer {
    public enum BadgeStyle {
        case none
        case recording
        case processing
        case meetingDetected
    }

    private struct BarSpec {
        /// Normalized center Y in [0, 1] (0 = bottom, 1 = top)
        let centerY: CGFloat
        /// Normalized height relative to max drawable height
        let heightRatio: CGFloat
    }

    /// Matches the exact 7-bar "M" rhythm of MeetRec's AppIcon (C-4).
    private static let bars: [BarSpec] = [
        BarSpec(centerY: 0.50, heightRatio: 1.00),  // Outer left
        BarSpec(centerY: 0.62, heightRatio: 0.56),  // Upper left shoulder
        BarSpec(centerY: 0.48, heightRatio: 0.46),  // Mid-left dip
        BarSpec(centerY: 0.34, heightRatio: 0.42),  // Center V trough
        BarSpec(centerY: 0.48, heightRatio: 0.46),  // Mid-right rise
        BarSpec(centerY: 0.62, heightRatio: 0.56),  // Upper right shoulder
        BarSpec(centerY: 0.50, heightRatio: 1.00),  // Outer right
    ]

    public static func makeIcon(badge: BadgeStyle = .none) -> NSImage {
        let size = NSSize(width: 20, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let barWidth: CGFloat = 1.8
            let gap: CGFloat = 1.1
            let totalWidth = CGFloat(bars.count) * barWidth + CGFloat(bars.count - 1) * gap
            let startX = (rect.width - totalWidth) / 2.0

            let verticalPadding: CGFloat = 1.5
            let maxBarHeight = rect.height - verticalPadding * 2.0

            let barColor: NSColor
            switch badge {
            case .none:
                barColor = .black  // Template image: macOS auto-tints for light/dark menu bars
            case .processing, .meetingDetected:
                barColor = .labelColor
            case .recording:
                barColor = .systemRed
            }
            barColor.setFill()

            for (idx, bar) in bars.enumerated() {
                let x = startX + CGFloat(idx) * (barWidth + gap)
                let h = max(barWidth, maxBarHeight * bar.heightRatio)
                let centerY = verticalPadding + maxBarHeight * bar.centerY
                let y = max(verticalPadding, min(rect.height - verticalPadding - h, centerY - h / 2.0))
                let barRect = NSRect(x: x, y: y, width: barWidth, height: h)
                let path = NSBezierPath(
                    roundedRect: barRect,
                    xRadius: barWidth / 2.0,
                    yRadius: barWidth / 2.0
                )
                path.fill()
            }

            // Optional status dot badge in top-right corner
            switch badge {
            case .meetingDetected:
                drawBadgeDot(in: rect, color: .systemOrange)
            case .processing:
                drawBadgeDot(in: rect, color: .systemBlue)
            case .none, .recording:
                break
            }

            return true
        }

        // Pure template mode for idle so macOS automatically tints black/white for light/dark menu bars.
        image.isTemplate = (badge == .none)
        return image
    }

    private static func drawBadgeDot(in rect: NSRect, color: NSColor) {
        let dotSize: CGFloat = 5.0
        let dotRect = NSRect(
            x: rect.width - dotSize,
            y: rect.height - dotSize,
            width: dotSize,
            height: dotSize
        )
        color.setFill()
        NSBezierPath(ovalIn: dotRect).fill()
    }
}
