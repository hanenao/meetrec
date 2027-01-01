import CoreAudio
import Foundation

public struct DetectedMeetingApp: Sendable, Equatable, Identifiable {
    public let id: String
    public let appName: String
    public let bundleID: String
    public let pid: pid_t
    public let isBrowserBased: Bool

    public init(appName: String, bundleID: String, pid: pid_t, isBrowserBased: Bool) {
        self.id = "\(bundleID)#\(pid)"
        self.appName = appName
        self.bundleID = bundleID
        self.pid = pid
        self.isBrowserBased = isBrowserBased
    }
}

public struct MonitoredMeetingAppCatalog {
    public struct Entry: Sendable {
        public let bundleID: String
        public let displayName: String
        public let isBrowser: Bool
    }

    public static let entries: [Entry] = [
        // Dedicated conferencing apps
        Entry(bundleID: "us.zoom.xos", displayName: "Zoom", isBrowser: false),
        Entry(bundleID: "com.microsoft.teams", displayName: "Microsoft Teams", isBrowser: false),
        Entry(bundleID: "com.microsoft.teams2", displayName: "Microsoft Teams", isBrowser: false),
        Entry(bundleID: "com.tinyspeck.slackmacgap", displayName: "Slack ハドル", isBrowser: false),
        Entry(bundleID: "com.hnc.Discord", displayName: "Discord", isBrowser: false),
        Entry(bundleID: "Cisco-Systems.Spark", displayName: "Webex", isBrowser: false),
        Entry(bundleID: "com.apple.FaceTime", displayName: "FaceTime", isBrowser: false),
        // Browsers (Google Meet / Zoom Web / Teams Web / Gather / Whereby)
        Entry(bundleID: "com.google.Chrome", displayName: "Google Chrome（Meet / Web会議）", isBrowser: true),
        Entry(bundleID: "company.thebrowser.Browser", displayName: "Arc（Meet / Web会議）", isBrowser: true),
        Entry(bundleID: "com.apple.Safari", displayName: "Safari（Meet / Web会議）", isBrowser: true),
        Entry(bundleID: "com.brave.Browser", displayName: "Brave（Meet / Web会議）", isBrowser: true),
        Entry(bundleID: "com.microsoft.edgemac", displayName: "Microsoft Edge（Meet / Web会議）", isBrowser: true),
        Entry(bundleID: "org.mozilla.firefox", displayName: "Firefox（Meet / Web会議）", isBrowser: true),
    ]

    public static func match(bundleID: String) -> Entry? {
        entries.first { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }
    }
}

/// Inspects macOS Core Audio active process objects to detect when Zoom, Teams, Slack Huddle,
/// or a browser (Google Meet, etc.) is actively using microphone input for a live meeting.
@available(macOS 14.2, *)
public enum MeetingProcessDetector {
    public static func detectActiveMeetingApps() -> [DetectedMeetingApp] {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let processObjects = fetchAudioProcessObjectIDs()
        var detected: [DetectedMeetingApp] = []
        var seenBundleIDs = Set<String>()

        for objectID in processObjects {
            guard let pid = readPID(of: objectID), pid != myPID else { continue }
            guard let bundleID = readBundleID(of: objectID), !bundleID.isEmpty else { continue }
            guard let entry = MonitoredMeetingAppCatalog.match(bundleID: bundleID) else { continue }

            // Require active microphone input to avoid false positives when watching YouTube in Chrome
            let isUsingInput = readBoolProperty(of: objectID, selector: kAudioProcessPropertyIsRunningInput)
            guard isUsingInput else { continue }

            if seenBundleIDs.insert(bundleID.lowercased()).inserted {
                detected.append(
                    DetectedMeetingApp(
                        appName: entry.displayName,
                        bundleID: bundleID,
                        pid: pid,
                        isBrowserBased: entry.isBrowser
                    )
                )
            }
        }
        return detected
    }

    private static func fetchAudioProcessObjectIDs() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard
            AudioObjectGetPropertyDataSize(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                0,
                nil,
                &dataSize
            ) == noErr, dataSize > 0
        else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        var objects = Array(repeating: AudioObjectID(kAudioObjectUnknown), count: count)
        let status = objects.withUnsafeMutableBytes { rawBuf -> OSStatus in
            guard let base = rawBuf.baseAddress else { return -1 }
            return AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                0,
                nil,
                &dataSize,
                base
            )
        }
        return status == noErr ? objects : []
    }

    private static func readPID(of objectID: AudioObjectID) -> pid_t? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &pid)
        return status == noErr ? pid : nil
    }

    private static func readBundleID(of objectID: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyBundleID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &cfStr)
        guard status == noErr, let unwrapped = cfStr?.takeRetainedValue() else {
            return nil
        }
        return unwrapped as String
    }

    private static func readBoolProperty(of objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value)
        return status == noErr && value != 0
    }
}
