import AppKit
import MeetRecCore
import SwiftUI

@main
struct MeetRecApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @StateObject private var appState = AppState()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        // Not a WindowGroup, which would open another copy each time the menu bar asks for the main window.
        Window("MeetRec", id: "main") {
            MainContentView()
                .environmentObject(appState)
                .frame(minWidth: 960, minHeight: 620)
                .sheet(isPresented: $appState.showOnboarding) {
                    OnboardingView()
                        .environmentObject(appState)
                }
        }
        .commands { MeetRecCommands(appState: appState) }

        MenuBarExtra {
            MenuBarView()
                .environmentObject(appState)
        } label: {
            menuBarLabel
                // The menu bar item exists from launch on, even while the main window is closed.
                .onAppear {
                    appDelegate.openMainWindow = { openWindow(id: "main") }
                }
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environmentObject(appState)
                .frame(width: 800, height: 600)
        }
    }

    private var menuBarLabel: some View {
        Group {
            if appState.isRecording {
                HStack(spacing: 4) {
                    Image(nsImage: MenuBarIconRenderer.makeIcon(badge: .recording))
                    Text(shortElapsed(appState.recordingElapsed))
                        .monospacedDigit()
                    if !appState.recordingIssues.isEmpty {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .accessibilityLabel("録音に問題があります")
                    }
                }
            } else if appState.processingMeetingID != nil {
                Image(nsImage: MenuBarIconRenderer.makeIcon(badge: .processing))
            } else if appState.detectedMeetingApp != nil {
                Image(nsImage: MenuBarIconRenderer.makeIcon(badge: .meetingDetected))
            } else {
                Image(nsImage: MenuBarIconRenderer.makeIcon(badge: .none))
            }
        }
    }

    private func shortElapsed(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let m = total / 60
        let s = total % 60
        return String(format: "%02d:%02d", m, s)
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate {
    var openMainWindow: (() -> Void)?

    /// Clicking the Dock icon does not bring back a closed main window by itself.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !sender.windows.contains(where: { $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized) }) else {
            return true
        }
        openMainWindow?()
        return false
    }

    /// SwiftUI quits an app when its only `Window` closes; recording and processing go on in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
