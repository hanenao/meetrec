import AppKit
import SwiftUI

extension View {
    /// Runs the action for the space bar anywhere in this view's window, except where a space is being typed.
    func onSpaceKey(perform action: @escaping () -> Void) -> some View {
        background(SpaceKeyMonitor(action: action).accessibilityHidden(true))
    }
}

private struct SpaceKeyMonitor: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> SpaceKeyView { SpaceKeyView() }

    func updateNSView(_ view: SpaceKeyView, context: Context) { view.action = action }
}

final class SpaceKeyView: NSView {
    var action: () -> Void = {}
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor =
            window == nil
            ? nil
            : NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.handles(event) else { return event }
                self.action()
                return nil
            }
    }

    func handles(_ event: NSEvent) -> Bool {
        guard event.charactersIgnoringModifiers == " ",
            event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
            !event.isARepeat,
            let window, event.window === window, window.attachedSheet == nil
        else { return false }
        switch window.firstResponder {
        case let text as NSText:
            return !text.isEditable
        case nil, is NSWindow, is NSTableView:
            return true
        default:
            // With keyboard navigation turned on, this can be a control that the space bar presses.
            return !NSApp.isFullKeyboardAccessEnabled
        }
    }
}
