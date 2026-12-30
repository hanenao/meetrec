import MeetRecCore
import SwiftUI

struct OnboardingView: View {
    @EnvironmentObject private var appState: AppState
    @State private var step: Int = 0

    private let memoryGB = SystemMemoryAdvisor.physicalMemoryGB
    private let preset = SystemMemoryAdvisor.recommendedPreset()

    var body: some View {
        VStack(spacing: 0) {
            // Step indicator
            HStack(spacing: 8) {
                ForEach(0..<4, id: \.self) { idx in
                    Capsule()
                        .fill(idx <= step ? Color.accentColor : Color.secondary.opacity(0.25))
                        .frame(height: 5)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)

            Group {
                switch step {
                case 0: welcomeStep
                case 1: permissionsStep
                case 2: modelsStep
                default: llmStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)

            Divider()

            HStack {
                if step > 0 {
                    Button("戻る") { step -= 1 }
                }
                Spacer()
                if step < 3 {
                    Button("次へ") { step += 1 }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("MeetRec を使い始める") {
                        appState.completeOnboarding()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(16)
        }
        .onAppear {
            appState.permissions.refresh()
            appState.refreshModelStates()
        }
    }

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("MeetRec へようこそ", systemImage: "waveform.circle.fill")
                .font(.largeTitle.weight(.bold))

            Text("会議ボットなし・仮想オーディオドライバなしで、オンライン会議の録音・文字起こし・話者分離・議事録作成をすべてローカルで完結できる macOS ネイティブアプリです。")
                .font(.body)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 12) {
                featureRow(icon: "mic.and.signal.meter", title: "2トラック分離録音", desc: "マイク（自分）とシステム音声（相手）を自動分離録音します。")
                featureRow(icon: "cpu", title: "省メモリ・低発熱パイプライン", desc: "会議中は録音のみ。終了後にモデルを逐次ロード＆解放します。")
                featureRow(icon: "lock.shield", title: "完全ローカル＆プライバシー重視", desc: "クラウド LLM を明示設定しない限り外部送信は一切行いません。")
            }
            .padding(.top, 8)
            Spacer()
        }
    }

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("macOS 権限の設定")
                .font(.title2.weight(.bold))
            Text("仮想ドライバなしで 2 トラック録音を行うため、マイクとシステム音声キャプチャの許可が必要です。")
                .foregroundStyle(.secondary)

            GroupBox {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("1. マイクアクセス（自分側の録音）")
                            .font(.headline)
                        Text("現在の状態: \(appState.permissions.microphoneState.label)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if appState.permissions.microphoneState == .authorized {
                        Label("許可済み", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        Button("権限をリクエスト") {
                            Task { _ = await appState.permissions.requestMicrophonePermission() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(8)
            }

            GroupBox {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("2. システム音声録音（相手側の録音）")
                            .font(.headline)
                        Text("初回録音時に macOS の許可ダイアログが表示されます。許可されない場合はシステム設定の「画面収録とシステムオーディオ録音」から MeetRec を ON にしてください。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("システム設定を開く") {
                        appState.permissions.openAudioCaptureSettings()
                    }
                }
                .padding(8)
            }

            Label("ヒント: スピーカー出力がマイクに回り込むのを防ぐため、イヤホン／ヘッドセットの利用を推奨します。", systemImage: "headphones")
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer()
        }
    }

    private var modelsStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("ローカル AI モデルの準備")
                .font(.title2.weight(.bold))

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: "memorychip")
                            .font(.title2)
                            .foregroundStyle(.blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("検出メモリ: \(memoryGB) GB — \(preset.title)")
                                .font(.subheadline.weight(.semibold))
                            Text(preset.recommendationSummary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(appState.isBatchDownloadingModels ? "ダウンロード中..." : "推奨セットを一括 DL") {
                            appState.downloadRecommendedModels()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(appState.isBatchDownloadingModels)
                    }

                    if appState.isBatchDownloadingModels || appState.batchDownloadStatusText != nil {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(appState.batchDownloadStatusText ?? "")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer()
                                Text("\(Int((appState.batchDownloadFraction * 100).rounded()))%")
                                    .font(.caption2.monospacedDigit().weight(.semibold))
                            }
                            ProgressView(value: appState.batchDownloadFraction, total: 1.0)
                                .progressViewStyle(.linear)
                        }
                    }
                }
                .padding(6)
            }

            ScrollView {
                VStack(spacing: 8) {
                    ForEach(ModelCatalog.allAssets) { asset in
                        ModelAssetRow(asset: asset)
                    }
                }
            }
        }
    }

    private var llmStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("議事録整形（LLM）の選び方")
                .font(.title2.weight(.bold))
            Text("API キーなしでも「プロンプト付きワンクリックコピー」ですぐに使えます。自動整形を使う場合はプロファイルを選択してください（後から設定画面で変更可能です）。")
                .foregroundStyle(.secondary)

            Picker("使用する LLM プロファイル", selection: $appState.settings.selectedLLMProfileID) {
                Text("設定しない（ワンクリックコピーを使う）").tag(Optional<UUID>.none)
                ForEach(appState.settings.llmProfiles) { profile in
                    Text("\(profile.name) — \(profile.model)").tag(Optional(profile.id))
                }
            }
            .onChange(of: appState.settings.selectedLLMProfileID) { _, _ in
                appState.saveSettings()
            }

            Toggle("録音・文字起こし完了後に自動で議事録を作成する", isOn: $appState.settings.autoSummarizeAfterRecording)
                .disabled(appState.settings.selectedLLMProfileID == nil)
                .onChange(of: appState.settings.autoSummarizeAfterRecording) { _, _ in
                    appState.saveSettings()
                }

            Text("※ BYOK API キー（OpenAI / Gemini / OpenRouter 等）や詳細エンドポイントは、起動後の「設定 (⌘,) → LLM 連携」から安全に Keychain へ登録できます。")
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer()
        }
    }

    private func featureRow(icon: String, title: String, desc: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(desc).font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

struct ModelAssetRow: View {
    @EnvironmentObject private var appState: AppState
    let asset: ModelAsset

    var body: some View {
        let state = appState.modelStates[asset.id] ?? .notInstalled

        GroupBox {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(asset.name)
                            .font(.subheadline.weight(.semibold))
                        if asset.recommendedForLightweight {
                            Text("推奨")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(.blue.opacity(0.15), in: Capsule())
                                .foregroundStyle(.blue)
                        }
                    }
                    Text(asset.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if case .downloading(let progress, let msg) = state {
                        HStack(spacing: 8) {
                            ProgressView(value: max(0, min(1, progress)), total: 1.0)
                                .progressViewStyle(.linear)
                            Text("\(Int((max(0, min(1, progress)) * 100).rounded()))%")
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .frame(width: 36, alignment: .trailing)
                        }
                        Text(msg)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else if case .failed(let err) = state {
                        Text(err)
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .lineLimit(2)
                    }
                }

                Spacer()

                switch state {
                case .notInstalled, .failed:
                    Button("DL (\(ModelManager.formatByteCount(asset.estimatedBytes)))") {
                        appState.downloadModel(asset)
                    }
                    .buttonStyle(.bordered)
                case .downloading:
                    ProgressView()
                        .controlSize(.small)
                case .installed(let bytes):
                    HStack(spacing: 8) {
                        Label(ModelManager.formatByteCount(bytes), systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                        Button(role: .destructive) {
                            appState.deleteModel(asset)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .help("ワンクリック削除")
                    }
                }
            }
            .padding(4)
        }
    }
}
