import AppKit
import MeetRecCore
import SwiftUI

@main
struct MeetRecApp: App {
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup("MeetRec", id: "main") {
            MainContentView()
                .environmentObject(appState)
                .frame(minWidth: 960, minHeight: 620)
                .sheet(isPresented: $appState.showOnboarding) {
                    OnboardingView()
                        .environmentObject(appState)
                        .frame(width: 680, height: 540)
                }
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button(appState.isRecording ? "録音を停止" : "録音を開始") {
                    appState.toggleRecording()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            }
        }

        MenuBarExtra {
            MenuBarView()
                .environmentObject(appState)
        } label: {
            if appState.isRecording {
                HStack(spacing: 4) {
                    Image(systemName: "record.circle.fill")
                        .symbolRenderingMode(.multicolor)
                    Text(shortElapsed(appState.recordingElapsed))
                        .monospacedDigit()
                }
            } else if appState.processingMeetingID != nil {
                Image(systemName: "waveform.badge.magnifyingglass")
            } else if appState.detectedMeetingApp != nil {
                Image(systemName: "waveform.badge.plus")
                    .symbolRenderingMode(.multicolor)
            } else {
                Image(systemName: "waveform.circle")
            }
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environmentObject(appState)
                .frame(width: 720, height: 540)
        }
    }

    private func shortElapsed(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let m = total / 60
        let s = total % 60
        return String(format: "%02d:%02d", m, s)
    }
}
