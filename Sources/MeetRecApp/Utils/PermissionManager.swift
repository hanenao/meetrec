import AVFoundation
import AppKit
import Foundation

public enum PermissionState: Equatable, Sendable {
    case authorized
    case denied
    case notDetermined

    public var label: String {
        switch self {
        case .authorized: return "許可済み"
        case .denied: return "拒否されています"
        case .notDetermined: return "未設定"
        }
    }
}

@MainActor
public final class PermissionManager: ObservableObject {
    @Published public private(set) var microphoneState: PermissionState = .notDetermined

    public init() {
        refresh()
    }

    public func refresh() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            microphoneState = .authorized
        case .denied, .restricted:
            microphoneState = .denied
        case .notDetermined:
            microphoneState = .notDetermined
        @unknown default:
            microphoneState = .notDetermined
        }
    }

    public func requestMicrophonePermission() async -> Bool {
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        refresh()
        return granted
    }

    public func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    public func openAudioCaptureSettings() {
        // macOS Sonoma / Sequoia: Screen & System Audio Recording pane
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            _ = url
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}
