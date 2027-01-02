import AppKit
import MeetRecCore
import SwiftUI

/// What has to be in place for the first meeting, each with its next step.
struct SetupChecklist: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            Group {
                MicrophoneSetupRow(permissions: appState.permissions)
                Divider().padding(.horizontal, -14)
                systemAudioRow
                Divider().padding(.horizontal, -14)
                ModelSetupRow()
                Divider().padding(.horizontal, -14)
                SummarySetupRow()
            }
            .padding(.horizontal, 14)
        }
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
        .onAppear {
            appState.permissions.refresh()
            appState.refreshModelStates()
        }
    }

    private var systemAudioRow: some View {
        SetupRow(
            state: appState.hasHeardSystemAudio ? .done : .upcoming,
            title: "相手の声",
            detail: appState.hasHeardSystemAudio
                ? "これまでの録音で確認できています。"
                : "最初の録音のときに macOS が許可を求めます。「許可」を選んでください。"
        ) {
            if !appState.hasHeardSystemAudio {
                Button("システム設定を開く") { appState.permissions.openAudioCaptureSettings() }
                    .buttonStyle(.link)
            }
        }
    }
}

enum SetupState {
    case done, needed, upcoming, optional

    var label: String {
        switch self {
        case .done: return "準備完了"
        case .needed: return "準備が必要"
        case .upcoming: return "録音時に確認"
        case .optional: return "任意"
        }
    }
}

struct SetupRow<Action: View>: View {
    let state: SetupState
    let title: String
    let detail: String
    /// 0...1 while something is being downloaded.
    var progress: Double?
    @ViewBuilder let action: Action

    var body: some View {
        HStack(spacing: 12) {
            icon
                .font(.title3)
                .frame(width: 24)
                .accessibilityLabel(state.label)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                        .fontWeight(.medium)
                    if state == .optional {
                        Text("任意")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                }
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let progress {
                    ProgressView(value: progress)
                        .accessibilityLabel("ダウンロードの進み具合")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            action
        }
        .padding(.vertical, 11)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var icon: some View {
        switch state {
        case .done:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .needed:
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
        case .upcoming, .optional:
            Image(systemName: "circle.dashed").foregroundStyle(.secondary)
        }
    }
}

private struct MicrophoneSetupRow: View {
    /// `AppState` does not pass on changes of this object.
    @ObservedObject var permissions: PermissionManager

    var body: some View {
        SetupRow(state: permissions.microphoneState == .authorized ? .done : .needed, title: "マイク", detail: detail) {
            switch permissions.microphoneState {
            case .authorized:
                EmptyView()
            case .notDetermined:
                Button("許可する") {
                    Task { _ = await permissions.requestMicrophonePermission() }
                }
            case .denied:
                Button("システム設定を開く") { permissions.openMicrophoneSettings() }
            }
        }
        // The user may just have come back from System Settings.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissions.refresh()
        }
    }

    private var detail: String {
        switch permissions.microphoneState {
        case .authorized: return "自分の声を録音できます。"
        case .notDetermined: return "自分の声を録音するために許可が必要です。"
        case .denied: return "許可されていません。システム設定で MeetRec をオンにしてください。"
        }
    }
}

/// The models needed by the current settings, downloaded together.
struct ModelSetupRow: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        let missing = appState.missingRequiredAssets
        SetupRow(
            state: missing.isEmpty ? .done : .needed,
            title: "文字起こしのモデル",
            detail: detail(missing: missing),
            progress: appState.isBatchDownloadingModels ? appState.batchDownloadFraction : nil
        ) {
            if !missing.isEmpty && !appState.isBatchDownloadingModels {
                Button("ダウンロード") { appState.downloadRequiredModels() }
                    .disabled(missing.allSatisfy(isDownloading))
            }
        }
    }

    private func detail(missing: [ModelAsset]) -> String {
        if appState.isBatchDownloadingModels {
            return "ダウンロード中です（\(Int(appState.batchDownloadFraction * 100))%）。録音は先に始められます。"
        }
        if missing.isEmpty { return "この Mac の中で文字起こしできます。" }
        let size = ModelManager.formatByteCount(missing.map(\.estimatedBytes).reduce(0, +))
        return "文字起こしの前に一度だけダウンロードします（約 \(size)）。"
    }

    private func isDownloading(_ asset: ModelAsset) -> Bool {
        if case .downloading = appState.modelStates[asset.id] { return true }
        return false
    }
}

private struct SummarySetupRow: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SetupRow(state: state, title: "議事録を作る AI", detail: detail) {
                HStack(spacing: 8) {
                    if state == .needed {
                        Button("設定を開く", action: openAISettings)
                    }
                    serviceMenu
                }
            }
            if case .ready = appState.summarySetup {
                Toggle("録音が終わったら自動で議事録を作る", isOn: $appState.settings.autoSummarizeAfterRecording)
                    .toggleStyle(.checkbox)
                    .font(.callout)
                    .padding(.leading, 36)
                    .padding(.bottom, 12)
                    .onChange(of: appState.settings.autoSummarizeAfterRecording) { appState.saveSettings() }
            }
        }
    }

    private var serviceMenu: some View {
        Menu(appState.settings.activeLLMProfile == nil ? "選ぶ" : "変更") {
            let profiles = appState.settings.llmProfiles
            Section("この Mac の中で処理") {
                ForEach(profiles.filter(\.isLocal), content: serviceButton)
            }
            Section("文字起こしを外部のサービスに送信") {
                ForEach(profiles.filter { !$0.isLocal }, content: serviceButton)
            }
            Divider()
            if appState.settings.activeLLMProfile != nil {
                Button("使わない") { select(nil) }
            }
            Button("詳しい設定...", action: openAISettings)
        }
        .fixedSize()
        .accessibilityLabel("議事録を作る AI を選ぶ")
    }

    private func serviceButton(_ profile: LLMProfile) -> some View {
        Button(profile.name) { select(profile.id) }
    }

    private func select(_ id: UUID?) {
        appState.settings.selectedLLMProfileID = id
        appState.saveSettings()
    }

    private func openAISettings() {
        appState.settingsTab = .ai
        openSettings()
    }

    private var state: SetupState {
        switch appState.summarySetup {
        case .notChosen: return .optional
        case .missingAPIKey, .missingCommand, .notSignedIn: return .needed
        case .ready: return .done
        }
    }

    private var detail: String {
        switch appState.summarySetup {
        case .notChosen:
            return "文字起こしを要約して議事録にします。使わなくても文字起こしはできます。"
        case .missingAPIKey(let profile):
            return "\(profile.name) の API キーを入力してください。"
        case .missingCommand(let profile, let name):
            return "\(profile.name) に必要な \(name) コマンドが見つかりません。"
        case .notSignedIn(let profile):
            return "\(profile.name) を使うにはログインしてください。"
        case .ready(let profile):
            return profile.isLocal
                ? "\(profile.name)（\(profile.model)）を使います。"
                : "\(profile.name) に文字起こしを送って作ります。"
        }
    }
}
