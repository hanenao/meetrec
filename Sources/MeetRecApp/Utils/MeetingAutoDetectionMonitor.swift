import Foundation
import MeetRecCore
import UserNotifications

/// Periodically monitors macOS Core Audio active processes to detect Zoom / Meet / Teams / Slack Huddle
/// meetings and notify the user to start recording.
@MainActor
public final class MeetingAutoDetectionMonitor: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published public private(set) var detectedApp: DetectedMeetingApp?

    private var timer: Timer?
    private var isEnabled: Bool = true
    private var isRecordingProvider: () -> Bool = { false }
    private var onStartRecordingRequested: ((DetectedMeetingApp) -> Void)?
    private var cooldownByBundleID: [String: Date] = [:]
    private let cooldownSeconds: TimeInterval = 15 * 60
    private var notificationsAuthorized = false

    private nonisolated static let categoryID = "MEETREC_MEETING_DETECTED"
    private static let startActionID = "MEETREC_START_RECORDING"

    public override init() {
        super.init()
    }

    public func configure(
        enabled: Bool,
        isRecording: @escaping () -> Bool,
        onStartRecording: @escaping (DetectedMeetingApp) -> Void
    ) {
        self.isEnabled = enabled
        self.isRecordingProvider = isRecording
        self.onStartRecordingRequested = onStartRecording

        setupNotificationsIfAvailable()
        if enabled {
            startPolling()
        } else {
            stopPolling()
            detectedApp = nil
        }
    }

    public func setEnabled(_ enabled: Bool) {
        self.isEnabled = enabled
        if enabled {
            startPolling()
        } else {
            stopPolling()
            detectedApp = nil
        }
    }

    public func dismissCurrentDetection(snoozeMinutes: Int = 15) {
        if let app = detectedApp {
            cooldownByBundleID[app.bundleID.lowercased()] = Date().addingTimeInterval(TimeInterval(snoozeMinutes * 60))
        }
        detectedApp = nil
    }

    private func startPolling() {
        stopPolling()
        timer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollOnce()
            }
        }
        pollOnce()
    }

    private func stopPolling() {
        timer?.invalidate()
        timer = nil
    }

    private func pollOnce() {
        guard isEnabled else {
            detectedApp = nil
            return
        }
        if isRecordingProvider() {
            detectedApp = nil
            return
        }
        guard #available(macOS 14.2, *) else { return }

        let activeApps = MeetingProcessDetector.detectActiveMeetingApps()
        let now = Date()

        // If previously detected app is no longer active, clear banner
        if let current = detectedApp,
            !activeApps.contains(where: { $0.bundleID.caseInsensitiveCompare(current.bundleID) == .orderedSame })
        {
            detectedApp = nil
        }

        for app in activeApps {
            let key = app.bundleID.lowercased()
            if let cooldownUntil = cooldownByBundleID[key], cooldownUntil > now {
                continue
            }
            if detectedApp?.bundleID.caseInsensitiveCompare(app.bundleID) != .orderedSame {
                detectedApp = app
                cooldownByBundleID[key] = now.addingTimeInterval(cooldownSeconds)
                postNotification(for: app)
            }
            break
        }
    }

    private func setupNotificationsIfAvailable() {
        // Guard against running outside a proper .app bundle
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self

        let startAction = UNNotificationAction(
            identifier: Self.startActionID,
            title: "録音を開始",
            options: [.foreground]
        )
        let category = UNNotificationCategory(
            identifier: Self.categoryID,
            actions: [startAction],
            intentIdentifiers: []
        )
        center.setNotificationCategories([category])

        Task {
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            self.notificationsAuthorized = granted
        }
    }

    private func postNotification(for app: DetectedMeetingApp) {
        guard notificationsAuthorized, Bundle.main.bundleURL.pathExtension == "app" else { return }
        let content = UNMutableNotificationContent()
        content.title = "会議を検知しました"
        content.body = "\(app.appName) で音声通話が開始されました。MeetRec で 2 トラック録音を開始しますか？"
        content.sound = .default
        content.categoryIdentifier = Self.categoryID
        content.userInfo = [
            "appName": app.appName,
            "bundleID": app.bundleID,
            "pid": Int(app.pid),
            "isBrowser": app.isBrowserBased,
        ]

        let request = UNNotificationRequest(
            identifier: "meetrec.detected.\(app.bundleID)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    /// Posts a plain informational notification (no recording action attached).
    public func postNotice(title: String, body: String) {
        guard notificationsAuthorized, Bundle.main.bundleURL.pathExtension == "app" else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "meetrec.notice.\(UUID().uuidString)", content: content, trigger: nil)
        )
    }

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        // Only the "meeting detected" notification starts a recording when clicked.
        guard response.notification.request.content.categoryIdentifier == Self.categoryID else { return }
        let info = response.notification.request.content.userInfo
        let appName = info["appName"] as? String ?? "オンライン会議"
        let bundleID = info["bundleID"] as? String ?? ""
        let pid = pid_t(info["pid"] as? Int ?? 0)
        let isBrowser = info["isBrowser"] as? Bool ?? false
        let actionID = response.actionIdentifier

        await MainActor.run {
            let detected = DetectedMeetingApp(
                appName: appName,
                bundleID: bundleID,
                pid: pid,
                isBrowserBased: isBrowser
            )
            if actionID == Self.startActionID || actionID == UNNotificationDefaultActionIdentifier {
                self.onStartRecordingRequested?(detected)
            }
        }
    }

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
