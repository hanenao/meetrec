import MeetRecCore
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        TabView {
            GeneralSettingsTab()
                .tabItem { Label("一般", systemImage: "gearshape") }

            TranscriptionSettingsTab()
                .tabItem { Label("文字起こし・辞書", systemImage: "waveform") }

            VoiceprintsSettingsTab()
                .tabItem { Label("声紋メモリ", systemImage: "person.wave.2") }

            LLMSettingsTab()
                .tabItem { Label("LLM 連携", systemImage: "sparkles") }

            TemplatesSettingsTab()
                .tabItem { Label("テンプレート", systemImage: "doc.plaintext") }

            ModelsSettingsTab()
                .tabItem { Label("モデル管理", systemImage: "internaldrive") }
        }
        .padding(16)
    }
}

private struct GeneralSettingsTab: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Form {
            Section("ユーザー・録音") {
                TextField("自分（マイク側）の表示名", text: $appState.settings.selfDisplayName)
                Toggle("Zoom / Teams / Meet 等の会議開始を自動検知して通知する", isOn: $appState.settings.enableMeetingAutoDetection)
                Toggle("録音終了後に自動で LLM 議事録整形を実行する", isOn: $appState.settings.autoSummarizeAfterRecording)
                Toggle("文字起こし完了後に WAV 音声ファイルを自動削除して容量節約する", isOn: $appState.settings.deleteAudioAfterProcessing)
            }

            Section("Obsidian Vault / 自動エクスポート連携") {
                HStack {
                    TextField(
                        "保存先フォルダ（例: ~/Documents/Obsidian/Meetings）",
                        text: Binding(
                            get: { appState.settings.autoExportDirectoryPath ?? "" },
                            set: { appState.settings.autoExportDirectoryPath = $0.isEmpty ? nil : $0 }
                        )
                    )
                    Button("フォルダ選択...") {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false
                        panel.canChooseDirectories = true
                        panel.canCreateDirectories = true
                        if panel.runModal() == .OK, let url = panel.url {
                            appState.settings.autoExportDirectoryPath = url.path
                            appState.saveSettings()
                        }
                    }
                }

                Picker("書き出しモード", selection: $appState.settings.autoExportMode) {
                    ForEach(AutoExportMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                if appState.settings.autoExportMode == .dailyNoteAppend {
                    TextField("デイリーノート形式（例: yyyy-MM-dd.md）", text: $appState.settings.dailyNoteFilenameFormat)
                }

                TextField(
                    "Obsidian Vault 名（任意・直接開く用）",
                    text: Binding(
                        get: { appState.settings.obsidianVaultName ?? "" },
                        set: { appState.settings.obsidianVaultName = $0.isEmpty ? nil : $0 }
                    )
                )
            }

            Section("セットアップ") {
                Button("オンボーディングウィザードを再表示") {
                    appState.showOnboarding = true
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: appState.settings) { _, _ in
            appState.saveSettings()
        }
    }
}

private struct TranscriptionSettingsTab: View {
    @EnvironmentObject private var appState: AppState
    @State private var newTerm: String = ""
    @State private var newReading: String = ""
    @State private var newAliases: String = ""

    var body: some View {
        Form {
            Section("文字起こしエンジン (STT)") {
                Picker("使用エンジン", selection: $appState.settings.selectedSTTEngine) {
                    ForEach(STTEngineType.allCases) { engine in
                        Text(engine.displayName).tag(engine)
                    }
                }

                if appState.settings.selectedSTTEngine == .haasJaV15 {
                    Picker("Haas-ja-v1.5 出力スタイル", selection: $appState.settings.haasTranscriptMode) {
                        ForEach(HaasTranscriptMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }

                    TextField(
                        "speech バイナリパス（任意・空欄で自動検出）",
                        text: Binding(
                            get: { appState.settings.speechBinaryPathOverride ?? "" },
                            set: { appState.settings.speechBinaryPathOverride = $0.isEmpty ? nil : $0 }
                        )
                    )
                }
            }

            Section("話者分離 (Diarization)") {
                Toggle("システム音声の話者分離を有効にする（FluidAudio / CoreML）", isOn: $appState.settings.enableDiarization)
                Text("マイク音声（Track 1）は話者分離をスキップして 100%「自分」として扱い、システム音声（Track 2）のみに Pyannote + WeSpeaker を適用します。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("カスタム語彙辞書（単語ブースト＆表記統一）") {
                HStack(spacing: 8) {
                    TextField("登録語（例: MeetRec）", text: $newTerm)
                    TextField("読み（例: ミートレック）", text: $newReading)
                    TextField("誤認識エイリアス（カンマ区切り）", text: $newAliases)
                    Button("追加") {
                        addVocabularyEntry()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(newTerm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if appState.settings.vocabularyEntries.isEmpty {
                    Text("プロジェクト名や専門用語を登録すると、Haas-ja-v1.5 の認識ブーストと全エンジン共通の誤認識補正が有効になります。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach($appState.settings.vocabularyEntries) { $entry in
                        HStack(spacing: 8) {
                            TextField("登録語", text: $entry.term)
                                .frame(minWidth: 110)
                            TextField("読み", text: $entry.reading)
                                .frame(minWidth: 110)
                            TextField(
                                "誤認識エイリアス",
                                text: Binding(
                                    get: { entry.aliases.joined(separator: ", ") },
                                    set: { raw in
                                        entry.aliases = raw
                                            .split(separator: ",")
                                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                                            .filter { !$0.isEmpty }
                                    }
                                )
                            )
                            Button(role: .destructive) {
                                let idToRemove = entry.id
                                appState.settings.vocabularyEntries.removeAll { $0.id == idToRemove }
                                appState.saveSettings()
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: appState.settings) { _, _ in
            appState.saveSettings()
        }
    }

    private func addVocabularyEntry() {
        let term = newTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        let reading = newReading.trimmingCharacters(in: .whitespacesAndNewlines)
        let aliases = newAliases
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        appState.settings.vocabularyEntries.append(
            VocabularyEntry(term: term, reading: reading, aliases: aliases)
        )
        newTerm = ""
        newReading = ""
        newAliases = ""
        appState.saveSettings()
    }
}

private struct VoiceprintsSettingsTab: View {
    @EnvironmentObject private var appState: AppState
    @State private var renamingRecord: VoiceprintRecord?
    @State private var renameDraft: String = ""

    var body: some View {
        Form {
            Section("声紋メモリ設定") {
                Toggle("リネームした話者の声紋をローカル学習し、次回以降の会議で自動ラベル付けする", isOn: $appState.settings.enableVoiceprintMemory)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("一致判定しきい値（コサイン類似度）")
                        Spacer()
                        Text(String(format: "%.2f", appState.settings.voiceprintMatchThreshold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: $appState.settings.voiceprintMatchThreshold,
                        in: 0.55...0.90,
                        step: 0.01
                    )
                    Text("値が高いほど厳密に一致判定します（推奨: 0.70〜0.75）。特徴量のみローカル保存され外部送信はされません。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                if appState.voiceprints.isEmpty {
                    Text("まだ声紋が登録されていません。会議詳細画面で相手話者（Speaker 1 等）を実名にリネームすると自動で声紋が学習されます。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(appState.voiceprints) { record in
                        HStack {
                            Image(systemName: "person.wave.2.fill")
                                .foregroundStyle(.blue)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(record.displayName)
                                    .font(.subheadline.weight(.medium))
                                Text("学習回数: \(record.sampleCount) 回 ・ 更新: \(record.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                renameDraft = record.displayName
                                renamingRecord = record
                            } label: {
                                Image(systemName: "pencil")
                            }
                            .buttonStyle(.borderless)

                            Button(role: .destructive) {
                                appState.deleteVoiceprint(id: record.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                    }

                    Button("登録済み声紋をすべて削除", role: .destructive) {
                        appState.clearAllVoiceprints()
                    }
                }
            } header: {
                Text("登録済みの声紋（\(appState.voiceprints.count) 名）")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            appState.refreshVoiceprints()
        }
        .onChange(of: appState.settings) { _, _ in
            appState.saveSettings()
        }
        .sheet(item: $renamingRecord) { record in
            VStack(alignment: .leading, spacing: 14) {
                Text("声紋の話者名を変更")
                    .font(.headline)
                TextField("話者名", text: $renameDraft)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("キャンセル") { renamingRecord = nil }
                    Button("保存") {
                        appState.renameVoiceprint(id: record.id, newName: renameDraft)
                        renamingRecord = nil
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(20)
            .frame(width: 320)
        }
    }
}

private struct LLMSettingsTab: View {
    @EnvironmentObject private var appState: AppState
    @State private var editingProfileID: UUID?
    @State private var apiKeyDraft: String = ""
    @State private var testStatusMessage: String?
    @State private var isTesting = false

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("プロファイル")
                    .font(.headline)

                List(selection: $editingProfileID) {
                    ForEach(appState.settings.llmProfiles) { profile in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(profile.name).font(.subheadline.weight(.medium))
                                Text(profile.model).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if appState.settings.selectedLLMProfileID == profile.id {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            }
                        }
                        .tag(profile.id)
                    }
                }
                .frame(width: 210)

                HStack {
                    Menu {
                        Button("Claude (Anthropic 公式 API) を追加") {
                            let newProfile = LLMProfile(
                                name: "Claude (Anthropic 公式)",
                                providerType: .anthropic,
                                baseURL: "https://api.anthropic.com/v1",
                                model: "claude-sonnet-5-6",
                                requiresAPIKey: true,
                                maxTokens: 4096
                            )
                            appState.settings.llmProfiles.append(newProfile)
                            editingProfileID = newProfile.id
                            appState.saveSettings()
                        }
                        Button("OpenAI 互換 API を追加") {
                            let newProfile = LLMProfile(
                                name: "カスタム OpenAI 互換 API",
                                providerType: .openAICompatible,
                                baseURL: "https://api.openai.com/v1",
                                model: "gpt-4.1-mini"
                            )
                            appState.settings.llmProfiles.append(newProfile)
                            editingProfileID = newProfile.id
                            appState.saveSettings()
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 24)

                    Button {
                        guard let id = editingProfileID else { return }
                        appState.settings.llmProfiles.removeAll { $0.id == id }
                        if appState.settings.selectedLLMProfileID == id {
                            appState.settings.selectedLLMProfileID = nil
                        }
                        editingProfileID = appState.settings.llmProfiles.first?.id
                        appState.saveSettings()
                    } label: {
                        Image(systemName: "minus")
                    }
                    .disabled(editingProfileID == nil)
                }
            }

            if let idx = appState.settings.llmProfiles.firstIndex(where: { $0.id == editingProfileID }) {
                let profile = appState.settings.llmProfiles[idx]
                Form {
                    Section("接続設定") {
                        TextField("プロファイル名", text: $appState.settings.llmProfiles[idx].name)
                        Picker("API 形式", selection: $appState.settings.llmProfiles[idx].providerType) {
                            ForEach(LLMProviderType.allCases) { type in
                                Text(type.displayName).tag(type)
                            }
                        }
                        TextField("Base URL", text: $appState.settings.llmProfiles[idx].baseURL)
                        TextField("Model 名", text: $appState.settings.llmProfiles[idx].model)
                        Toggle("API Key が必要（クラウド BYOK）", isOn: $appState.settings.llmProfiles[idx].requiresAPIKey)
                        SecureField("API Key（Keychain に暗号化保存）", text: $apiKeyDraft)
                            .onChange(of: apiKeyDraft) { _, newValue in
                                appState.saveAPIKey(newValue, for: profile)
                            }
                    }

                    Section("推論制御・タイムアウト") {
                        if profile.providerType == .anthropic {
                            Stepper(
                                "最大出力トークン数: \(appState.settings.llmProfiles[idx].maxTokens)",
                                value: $appState.settings.llmProfiles[idx].maxTokens,
                                in: 512...16384,
                                step: 512
                            )
                        } else {
                            Toggle(
                                "思考出力を無効化 (Qwen3 等向け enable_thinking: false)",
                                isOn: $appState.settings.llmProfiles[idx].disableThinking
                            )
                        }
                        Stepper(
                            "タイムアウト: \(Int(appState.settings.llmProfiles[idx].timeoutSeconds)) 秒",
                            value: $appState.settings.llmProfiles[idx].timeoutSeconds,
                            in: 30...600,
                            step: 30
                        )
                    }

                    Section {
                        HStack {
                            Button(appState.settings.selectedLLMProfileID == profile.id ? "使用中" : "このプロファイルを使用") {
                                appState.settings.selectedLLMProfileID = profile.id
                                appState.saveSettings()
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(appState.settings.selectedLLMProfileID == profile.id)

                            Button("接続テスト") {
                                runConnectionTest(profile: appState.settings.llmProfiles[idx])
                            }
                            .disabled(isTesting)

                            if isTesting {
                                ProgressView().controlSize(.small)
                            }
                        }

                        if let msg = testStatusMessage {
                            Text(msg)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .formStyle(.grouped)
                .onChange(of: appState.settings.llmProfiles[idx]) { _, _ in
                    appState.saveSettings()
                }
            } else {
                Text("左から LLM プロファイルを選択してください")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            editingProfileID = appState.settings.selectedLLMProfileID ?? appState.settings.llmProfiles.first?.id
            loadDraftKey()
        }
        .onChange(of: editingProfileID) { _, _ in
            testStatusMessage = nil
            loadDraftKey()
        }
    }

    private func loadDraftKey() {
        guard let id = editingProfileID,
              let profile = appState.settings.llmProfiles.first(where: { $0.id == id }) else {
            apiKeyDraft = ""
            return
        }
        apiKeyDraft = appState.apiKey(for: profile)
    }

    private func runConnectionTest(profile: LLMProfile) {
        isTesting = true
        testStatusMessage = "接続テスト中..."
        let key = apiKeyDraft
        let client = appState.llmClient
        Task {
            do {
                let reply = try await client.testConnection(profile: profile, apiKey: key)
                testStatusMessage = "接続成功: \(reply)"
            } catch {
                testStatusMessage = "失敗: \(error.localizedDescription)"
            }
            isTesting = false
        }
    }
}

private struct TemplatesSettingsTab: View {
    @EnvironmentObject private var appState: AppState
    @State private var editingTemplateID: UUID?

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("議事録テンプレート")
                    .font(.headline)

                List(selection: $editingTemplateID) {
                    ForEach(appState.settings.templates) { tpl in
                        Text(tpl.name).tag(tpl.id)
                    }
                }
                .frame(width: 190)

                HStack {
                    Button {
                        let tpl = PromptTemplate(
                            name: "新規テンプレート",
                            systemPrompt: PromptTemplates.regularMeeting.systemPrompt,
                            userPromptTemplate: PromptTemplates.regularMeeting.userPromptTemplate,
                            isBuiltIn: false
                        )
                        appState.settings.templates.append(tpl)
                        editingTemplateID = tpl.id
                        appState.saveSettings()
                    } label: {
                        Image(systemName: "plus")
                    }

                    Button {
                        guard let id = editingTemplateID,
                              let tpl = appState.settings.templates.first(where: { $0.id == id }),
                              !tpl.isBuiltIn else { return }
                        appState.settings.templates.removeAll { $0.id == id }
                        editingTemplateID = appState.settings.templates.first?.id
                        appState.saveSettings()
                    } label: {
                        Image(systemName: "minus")
                    }
                    .disabled(
                        editingTemplateID == nil ||
                        appState.settings.templates.first(where: { $0.id == editingTemplateID })?.isBuiltIn == true
                    )
                }
            }

            if let idx = appState.settings.templates.firstIndex(where: { $0.id == editingTemplateID }) {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("テンプレート名", text: $appState.settings.templates[idx].name)
                        .textFieldStyle(.roundedBorder)

                    Text("システムプロンプト")
                        .font(.caption.weight(.semibold))
                    TextEditor(text: $appState.settings.templates[idx].systemPrompt)
                        .font(.body.monospaced())
                        .frame(height: 90)
                        .border(.quaternary)

                    Text("ユーザープロンプト（利用可能変数: {{meeting_title}}, {{date}}, {{participants}}, {{transcript}}）")
                        .font(.caption.weight(.semibold))
                    TextEditor(text: $appState.settings.templates[idx].userPromptTemplate)
                        .font(.body.monospaced())
                        .frame(maxHeight: .infinity)
                        .border(.quaternary)

                    HStack {
                        Button("デフォルトに設定") {
                            appState.settings.selectedTemplateID = appState.settings.templates[idx].id
                            appState.saveSettings()
                        }
                        .disabled(appState.settings.selectedTemplateID == appState.settings.templates[idx].id)
                        Spacer()
                    }
                }
                .onChange(of: appState.settings.templates[idx]) { _, _ in
                    appState.saveSettings()
                }
            }
        }
        .onAppear {
            editingTemplateID = appState.settings.selectedTemplateID
        }
    }
}

private struct ModelsSettingsTab: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("保存先: \(appState.store.modelsDirectory.path)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("合計ディスク使用量: \(ModelManager.formatByteCount(appState.totalModelBytes))（物理メモリ: \(SystemMemoryAdvisor.physicalMemoryGB) GB）")
                        .font(.subheadline.weight(.medium))
                }
                Spacer()
                Button("Finder で開く") {
                    appState.revealModelsFolderInFinder()
                }
                Button("再読み込み") {
                    appState.refreshModelStates()
                }
            }

            Divider()

            ScrollView {
                VStack(spacing: 8) {
                    ForEach(ModelCatalog.allAssets) { asset in
                        ModelAssetRow(asset: asset)
                    }
                }
            }
        }
        .onAppear {
            appState.refreshModelStates()
        }
    }
}
