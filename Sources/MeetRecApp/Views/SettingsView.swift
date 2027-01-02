import MeetRecCore
import SwiftUI

enum SettingsTab {
    case general, transcription, speakers, ai, templates, models
}

struct SettingsView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        TabView(selection: $appState.settingsTab) {
            GeneralSettingsTab()
                .tabItem { Label("一般", systemImage: "gearshape") }
                .tag(SettingsTab.general)

            TranscriptionSettingsTab()
                .tabItem { Label("文字起こし", systemImage: "waveform") }
                .tag(SettingsTab.transcription)

            SpeakersSettingsTab()
                .tabItem { Label("話者", systemImage: "person.wave.2") }
                .tag(SettingsTab.speakers)

            AISettingsTab()
                .tabItem { Label("AI", systemImage: "sparkles") }
                .tag(SettingsTab.ai)

            TemplatesSettingsTab()
                .tabItem { Label("テンプレート", systemImage: "doc.plaintext") }
                .tag(SettingsTab.templates)

            ModelsSettingsTab()
                .tabItem { Label("モデル", systemImage: "internaldrive") }
                .tag(SettingsTab.models)
        }
        .padding(16)
    }
}

// MARK: - Building blocks

/// Fields in a grouped form have no border of their own and look like plain text, so draw one.
private struct SettingsField: View {
    let title: String
    var help: String?
    var prompt = ""
    @Binding var text: String

    var body: some View {
        LabeledContent {
            TextField(title, text: $text, prompt: Text(prompt))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.leading)
                .frame(width: 280)
        } label: {
            SettingsLabel(title: title, help: help)
        }
    }
}

struct SettingsLabel: View {
    let title: String
    var help: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if let help {
                Text(help)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct SettingsWarning: View {
    let message: String

    var body: some View {
        // Only the symbol is colored: small orange text is hard to read on a light background.
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityLabel("注意")
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

private struct IconButton: View {
    let title: String
    let systemImage: String
    var role: ButtonRole?
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
                .frame(minWidth: 16, minHeight: 16)
        }
        .buttonStyle(.borderless)
        .help(title)
    }
}

private extension Binding where Value == String? {
    /// An empty field means "not set".
    var orEmpty: Binding<String> {
        Binding<String>(
            get: { wrappedValue ?? "" },
            set: { wrappedValue = $0.isEmpty ? nil : $0 }
        )
    }
}

private extension Binding {
    /// Unlike an index, stays valid in a field that is still on screen when the element is removed.
    func element<Element: Identifiable & Sendable>(_ element: Element) -> Binding<Element> where Value == [Element] {
        Binding<Element>(
            get: { wrappedValue.first { $0.id == element.id } ?? element },
            set: { newValue in
                if let index = wrappedValue.firstIndex(where: { $0.id == element.id }) { wrappedValue[index] = newValue }
            }
        )
    }
}

// MARK: - General

private struct GeneralSettingsTab: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            Section("録音") {
                SettingsField(title: "自分の名前", help: "文字起こしで自分の発言に付きます。", text: $appState.settings.selfDisplayName)
                Toggle(isOn: $appState.settings.enableMeetingAutoDetection) {
                    SettingsLabel(title: "会議の開始を知らせる", help: "Zoom、Teams、Meet などの通話が始まると、録音するかどうかを尋ねます。")
                }
            }

            Section("録音が終わったあと") {
                Toggle(isOn: $appState.settings.autoSummarizeAfterRecording) {
                    SettingsLabel(
                        title: "自動で議事録を作る",
                        help: appState.settings.activeLLMProfile.map { "\($0.name) を使います。" }
                            ?? "先に「AI」で、議事録を作る AI を選んでください。"
                    )
                }
                .disabled(appState.settings.activeLLMProfile == nil)
                Toggle(isOn: $appState.settings.deleteAudioAfterProcessing) {
                    SettingsLabel(title: "録音した音声を自動で削除する", help: "容量を節約できますが、聞き返しや文字起こしのやり直しはできなくなります。")
                }
            }

            Section("ファイルへの自動保存（Obsidian など）") {
                LabeledContent {
                    HStack {
                        TextField(
                            "保存先のフォルダ",
                            text: $appState.settings.autoExportDirectoryPath.orEmpty,
                            prompt: Text("保存しない")
                        )
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.leading)
                        Button("選ぶ...", action: chooseExportFolder)
                    }
                    .frame(width: 340)
                } label: {
                    SettingsLabel(title: "保存先のフォルダ", help: "空欄なら保存しません。")
                }

                if appState.settings.autoExportDirectoryPath != nil {
                    Picker("保存のしかた", selection: $appState.settings.autoExportMode) {
                        ForEach(AutoExportMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    if appState.settings.autoExportMode == .dailyNoteAppend {
                        SettingsField(
                            title: "ノートのファイル名",
                            help: "yyyy、MM、dd が年、月、日に置き換わります。",
                            prompt: "yyyy-MM-dd.md",
                            text: $appState.settings.dailyNoteFilenameFormat
                        )
                    }
                    SettingsField(
                        title: "Obsidian の保管庫の名前",
                        help: "共有ボタンの「Obsidian に保存して開く」で使います。",
                        prompt: "任意",
                        text: $appState.settings.obsidianVaultName.orEmpty
                    )
                }
            }

            Section {
                LabeledContent {
                    Button("確認する...") {
                        openWindow(id: "main")
                        appState.showOnboarding = true
                    }
                } label: {
                    SettingsLabel(title: "録音の準備", help: "マイクの許可、モデル、AI がそろっているかを確認します。")
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: appState.settings) { appState.saveSettings() }
    }

    private func chooseExportFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            appState.settings.autoExportDirectoryPath = url.path
        }
    }
}

// MARK: - Transcription

private struct TranscriptionSettingsTab: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Form {
            Section("文字起こし") {
                Picker("会議の言語", selection: $appState.settings.selectedSTTEngine) {
                    ForEach(STTEngineType.allCases) { engine in
                        Text(engine.displayName).tag(engine)
                    }
                }
                if appState.settings.selectedSTTEngine == .haasJaV15 {
                    Picker("文章の整え方", selection: $appState.settings.haasTranscriptMode) {
                        ForEach(HaasTranscriptMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                }
                if !appState.missingRequiredAssets.isEmpty {
                    ModelSetupRow()
                }
            }

            Section("録音中の速報") {
                Toggle(isOn: $appState.settings.enableLiveTranscription) {
                    SettingsLabel(
                        title: "録音しながら文字を表示する（日本語のみ）",
                        help: "正式な文字起こしは、これまでどおり録音のあとに作ります。録音中はメモリを約 1.6 GB 使い、発熱と電池の消費が増えます。次の録音から有効です。"
                    )
                }
                if appState.settings.enableLiveTranscription && SystemMemoryAdvisor.physicalMemoryGB <= 8 {
                    SettingsWarning(message: "メモリが 8 GB の Mac では、会議アプリの動きが重くなるおそれがあります。")
                }
            }

            VocabularySection()

            Section {
                DisclosureGroup("詳しい設定") {
                    SettingsField(
                        title: "speech プログラムの場所",
                        help: "自分で入れた speech.cpp を使う場合だけ指定します。",
                        prompt: "自動",
                        text: $appState.settings.speechBinaryPathOverride.orEmpty
                    )
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { appState.refreshModelStates() }
        .onChange(of: appState.settings) { appState.saveSettings() }
        .onChange(of: appState.settings.speechBinaryPathOverride) { appState.refreshModelStates() }
    }
}

private struct VocabularySection: View {
    @EnvironmentObject private var appState: AppState
    @State private var newTerm = ""
    @State private var newReading = ""
    @State private var newAliases = ""

    var body: some View {
        Section {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    Text("正しい表記")
                    Text("読み")
                    Text("間違いやすい表記")
                    Text("")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

                ForEach($appState.settings.vocabularyEntries) { $entry in
                    VocabularyRow(entry: $entry) {
                        appState.settings.vocabularyEntries.removeAll { [id = entry.id] in $0.id == id }
                    }
                }

                GridRow {
                    TextField("正しい表記", text: $newTerm, prompt: Text("例: MeetRec"))
                    TextField("読み", text: $newReading, prompt: Text("例: ミートレック"))
                    TextField("間違いやすい表記", text: $newAliases, prompt: Text("例: ミートレク、meet rec"))
                    Button("追加", action: add)
                        .disabled(newTerm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .onSubmit(add)
            }
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.leading)
        } header: {
            Text("単語の登録")
        } footer: {
            Text("「間違いやすい表記」を文字起こしのあとで正しい表記に直します。複数あるときは「、」で区切ってください。「読み」は録音中の速報で使います。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func add() {
        let term = newTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        appState.settings.vocabularyEntries.append(
            VocabularyEntry(
                term: term,
                reading: newReading.trimmingCharacters(in: .whitespacesAndNewlines),
                aliases: VocabularyEntry.aliases(from: newAliases)
            )
        )
        newTerm = ""
        newReading = ""
        newAliases = ""
    }
}

private struct VocabularyRow: View {
    @Binding var entry: VocabularyEntry
    let onDelete: () -> Void
    /// The text as typed; rebuilding it from the parsed list would swallow each separator.
    @State private var aliases: String

    init(entry: Binding<VocabularyEntry>, onDelete: @escaping () -> Void) {
        _entry = entry
        self.onDelete = onDelete
        _aliases = State(initialValue: entry.wrappedValue.aliases.joined(separator: "、"))
    }

    var body: some View {
        GridRow {
            TextField("正しい表記", text: $entry.term)
            TextField("読み", text: $entry.reading)
            TextField("間違いやすい表記", text: $aliases)
                .onChange(of: aliases) { _, text in
                    entry.aliases = VocabularyEntry.aliases(from: text)
                }
            IconButton(title: "「\(entry.term)」を削除", systemImage: "trash", role: .destructive, action: onDelete)
        }
    }
}

// MARK: - Speakers

private struct SpeakersSettingsTab: View {
    @EnvironmentObject private var appState: AppState
    @State private var renamingRecord: VoiceprintRecord?
    @State private var renameDraft = ""

    var body: some View {
        Form {
            Section("話者の判別") {
                Toggle(isOn: $appState.settings.enableDiarization) {
                    SettingsLabel(
                        title: "相手側の声を人ごとに分ける",
                        help: "「Speaker 1」のような仮の名前が付き、あとから変更できます。マイクの声は常に自分の発言になります。"
                    )
                }
            }

            Section("声を覚える") {
                Toggle(isOn: $appState.settings.enableVoiceprintMemory) {
                    SettingsLabel(
                        title: "名前を付けた人の声を覚える",
                        help: "次の会議から自動で名前が付きます。声の特徴だけをこの Mac に保存し、外部には送りません。"
                    )
                }
                if appState.settings.enableVoiceprintMemory {
                    LabeledContent {
                        Slider(value: $appState.settings.voiceprintMatchThreshold, in: 0.55...0.90, step: 0.01) {
                            Text("同じ人とみなす基準")
                        } minimumValueLabel: {
                            Text("ゆるい")
                        } maximumValueLabel: {
                            Text("厳しい")
                        }
                        .labelsHidden()
                        .font(.callout)
                        .frame(width: 280)
                    } label: {
                        SettingsLabel(
                            title: "同じ人とみなす基準",
                            help: "別の人の名前が付くときは厳しく、覚えたはずの名前が付かないときはゆるくします。"
                        )
                    }
                }
            }

            Section {
                if appState.voiceprints.isEmpty {
                    Text("まだありません。会議の話者に名前を付けると、ここに並びます。")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(appState.voiceprints) { record in
                        HStack(spacing: 12) {
                            SettingsLabel(
                                title: record.displayName,
                                help: "\(record.sampleCount) 回の会議から・\(record.updatedAt.formatted(date: .abbreviated, time: .omitted)) に更新"
                            )
                            Spacer()
                            IconButton(title: "「\(record.displayName)」の名前を変更", systemImage: "pencil") {
                                renameDraft = record.displayName
                                renamingRecord = record
                            }
                            IconButton(title: "「\(record.displayName)」の声を削除", systemImage: "trash", role: .destructive) {
                                appState.deleteVoiceprint(id: record.id)
                            }
                        }
                    }
                    Button("すべて削除", role: .destructive) {
                        appState.clearAllVoiceprints()
                    }
                }
            } header: {
                Text(appState.voiceprints.isEmpty ? "覚えた声" : "覚えた声（\(appState.voiceprints.count) 人）")
            }
        }
        .formStyle(.grouped)
        .onAppear { appState.refreshVoiceprints() }
        .onChange(of: appState.settings) { appState.saveSettings() }
        .sheet(item: $renamingRecord) { record in
            VStack(alignment: .leading, spacing: 14) {
                Text("名前を変更")
                    .font(.headline)
                TextField("名前", text: $renameDraft)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("キャンセル", role: .cancel) { renamingRecord = nil }
                        .keyboardShortcut(.cancelAction)
                    Button("保存") {
                        appState.renameVoiceprint(id: record.id, newName: renameDraft)
                        renamingRecord = nil
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(20)
            .frame(width: 320)
        }
    }
}

// MARK: - AI

private struct AISettingsTab: View {
    @EnvironmentObject private var appState: AppState
    @State private var editingProfileID: UUID?

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("議事録を作る AI")
                    .font(.headline)

                List(selection: $editingProfileID) {
                    ForEach(appState.settings.llmProfiles) { profile in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(profile.name)
                                    .fontWeight(.medium)
                                Text(profile.isLocal ? "この Mac の中で処理" : "外部に送信")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if appState.settings.selectedLLMProfileID == profile.id {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                                    .accessibilityLabel("使用中")
                            }
                        }
                        .padding(.vertical, 2)
                        .accessibilityElement(children: .combine)
                        .tag(profile.id)
                    }
                }
                .border(.separator)

                HStack(spacing: 4) {
                    addMenu
                    IconButton(title: "選んだ AI を一覧から削除", systemImage: "minus", action: removeProfile)
                        .disabled(editingProfileID == nil)
                }
            }
            .frame(width: 210)

            if let profile = appState.settings.llmProfiles.first(where: { $0.id == editingProfileID }) {
                AIProfileForm(profile: $appState.settings.llmProfiles.element(profile))
                    .id(profile.id)
            } else {
                Text("左の一覧から選んでください")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(12)
        .onAppear {
            editingProfileID = appState.settings.selectedLLMProfileID ?? appState.settings.llmProfiles.first?.id
        }
        .onChange(of: appState.settings) { appState.saveSettings() }
    }

    private var addMenu: some View {
        Menu {
            Button("ChatGPT（プラン）") { add(.chatGPTPlan()) }
            Button("Claude（claude コマンド）") { add(.claudeCode()) }
            Button("Claude（ant コマンドでログイン）") {
                add(
                    LLMProfile(
                        name: "Claude（ant コマンド）",
                        providerType: .anthropicAntCLI,
                        baseURL: "https://api.anthropic.com/v1",
                        model: "claude-sonnet-5-6",
                        requiresAPIKey: false,
                        maxTokens: 4096
                    ))
            }
            Button("Claude（API キー）") {
                add(
                    LLMProfile(
                        name: "Claude（API キー）",
                        providerType: .anthropic,
                        baseURL: "https://api.anthropic.com/v1",
                        model: "claude-sonnet-5-6",
                        requiresAPIKey: true,
                        maxTokens: 4096
                    ))
            }
            Button("そのほか（OpenAI 互換の API）") {
                add(
                    LLMProfile(
                        name: "新しい AI",
                        providerType: .openAICompatible,
                        baseURL: "https://api.openai.com/v1",
                        model: "gpt-4.1-mini"
                    ))
            }
        } label: {
            Label("AI を追加", systemImage: "plus")
                .labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("AI を追加")
    }

    private func add(_ profile: LLMProfile) {
        appState.settings.llmProfiles.append(profile)
        editingProfileID = profile.id
    }

    private func removeProfile() {
        guard let id = editingProfileID else { return }
        editingProfileID = appState.settings.llmProfiles.first { $0.id != id }?.id
        if appState.settings.selectedLLMProfileID == id {
            appState.settings.selectedLLMProfileID = nil
        }
        appState.settings.llmProfiles.removeAll { $0.id == id }
    }
}

private struct AIProfileForm: View {
    @EnvironmentObject private var appState: AppState
    @Binding var profile: LLMProfile
    @State private var apiKeyDraft = ""
    @State private var statusMessage: String?
    @State private var isBusy = false

    private var isInUse: Bool { appState.settings.selectedLLMProfileID == profile.id }

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    Button(isInUse ? "使うのをやめる" : "この AI を使う") {
                        appState.settings.selectedLLMProfileID = isInUse ? nil : profile.id
                    }
                } label: {
                    SettingsLabel(
                        title: isInUse ? "この AI を使用中" : "使用していません",
                        help: profile.isLocal
                            ? "文字起こしはこの Mac の外に出ません。"
                            : "議事録を作るとき、文字起こしがこのサービスに送られます。"
                    )
                }
            }

            Section("接続") {
                field("名前", text: $profile.name)
                if profile.supportedProviderTypes.count > 1 {
                    Picker("ログイン方法", selection: $profile.providerType) {
                        ForEach(profile.supportedProviderTypes) { type in
                            Text(type.displayName).tag(type)
                        }
                    }
                    .onChange(of: profile.providerType) { _, newType in
                        profile.requiresAPIKey = newType.canUseAPIKey
                        if newType == .anthropic && profile.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            profile.baseURL = "https://api.anthropic.com/v1"
                        }
                    }
                }
                if profile.providerType != .chatGPTPlan {
                    field("モデル", prompt: modelPrompt, text: $profile.model)
                }
                switch profile.providerType {
                case .chatGPTPlan:
                    ChatGPTConnection(model: $profile.model)
                case .claudeCode:
                    claudeStatus
                case .anthropicAntCLI:
                    antStatus
                case .openAICompatible, .anthropic:
                    field("接続先の URL", prompt: "https://", text: $profile.baseURL)
                    Toggle("API キーを使う", isOn: $profile.requiresAPIKey)
                    if profile.requiresAPIKey {
                        LabeledContent {
                            SecureField("API キー", text: $apiKeyDraft, prompt: Text("未入力"))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                                .multilineTextAlignment(.leading)
                                .frame(width: 220)
                                .onChange(of: apiKeyDraft) { _, key in
                                    appState.saveAPIKey(key, for: profile)
                                }
                        } label: {
                            SettingsLabel(title: "API キー", help: "macOS のキーチェーンに保存します。")
                        }
                    }
                }
                HStack(spacing: 8) {
                    Button("接続を確認", action: testConnection)
                        .disabled(isBusy || (profile.providerType == .chatGPTPlan && !appState.isSignedInToChatGPT))
                    if isBusy {
                        ProgressView().controlSize(.small)
                    }
                    if let statusMessage {
                        Text(statusMessage)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }

            Section {
                DisclosureGroup("詳しい設定") {
                    Stepper(value: $profile.timeoutSeconds, in: 30...600, step: 30) {
                        LabeledContent("待つ時間の上限", value: "\(Int(profile.timeoutSeconds)) 秒")
                    }
                    if profile.providerType == .openAICompatible {
                        Toggle(isOn: $profile.disableThinking) {
                            SettingsLabel(title: "考える過程を省く", help: "Qwen3 などで、議事録に考える過程が混ざるときにオンにします。")
                        }
                    } else if profile.providerType == .anthropic || profile.providerType == .anthropicAntCLI {
                        Stepper(value: $profile.maxTokens, in: 512...16384, step: 512) {
                            LabeledContent("議事録の長さの上限", value: "\(profile.maxTokens) トークン")
                        }
                    }
                    if profile.providerType == .anthropicAntCLI {
                        field("ant のプロファイル", prompt: "使用中のもの", text: $profile.antProfileName.orEmpty)
                        field("ant コマンドの場所", prompt: "自動", text: $profile.antBinaryPathOverride.orEmpty)
                    }
                    if profile.providerType == .claudeCode {
                        field("claude コマンドの場所", prompt: "自動", text: $profile.claudeBinaryPathOverride.orEmpty)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if profile.requiresAPIKey { apiKeyDraft = appState.apiKey(for: profile) }
        }
        .onChange(of: profile.requiresAPIKey) { _, isRequired in
            if isRequired { apiKeyDraft = appState.apiKey(for: profile) }
        }
    }

    /// Narrower than `SettingsField`: the list of services takes part of the width.
    private func field(_ title: String, prompt: String = "", text: Binding<String>) -> some View {
        LabeledContent(title) {
            TextField(title, text: text, prompt: Text(prompt))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.leading)
                .frame(width: 220)
        }
    }

    @ViewBuilder
    private var antStatus: some View {
        if AntBinaryLocator.resolveBinaryURL(overridePath: profile.antBinaryPathOverride) == nil {
            SettingsWarning(message: "ant コマンドが見つかりません。ターミナルで brew install anthropics/tap/ant を実行してください。")
        } else {
            HStack(spacing: 8) {
                Button("ブラウザでログイン") {
                    run("ブラウザでログインしてください...") { try await AntCLIClient().runBrowserLogin(profile: $0) }
                }
                Button("ログイン状態を確認") {
                    run("確認しています...") { try await AntCLIClient().checkAuthStatus(profile: $0) }
                }
            }
            .disabled(isBusy)
        }
    }

    private var modelPrompt: String {
        switch profile.providerType {
        case .claudeCode: return "例: sonnet"
        case .anthropic, .anthropicAntCLI: return "例: claude-sonnet-5-6"
        case .openAICompatible, .chatGPTPlan: return "例: qwen3:8b"
        }
    }

    @ViewBuilder
    private var claudeStatus: some View {
        if ClaudeCodeClient.resolveBinaryURL(overridePath: profile.claudeBinaryPathOverride) == nil {
            SettingsWarning(message: "claude コマンドが見つかりません。Claude Code をインストールし、ターミナルで claude auth login を実行してください。")
        } else {
            LabeledContent {
                Button("ログイン状態を確認") {
                    run("確認しています...") {
                        try await ClaudeCodeClient().status(overridePath: $0.claudeBinaryPathOverride).summary
                    }
                }
                .disabled(isBusy)
            } label: {
                SettingsLabel(title: "Claude Code", help: "この Mac の Claude Code に、いまのログインのまま議事録を頼みます。")
            }
        }
    }

    private func testConnection() {
        let key = apiKeyDraft
        let client = appState.llmClient
        run("接続しています...") { profile in
            let reply = try await client.testConnection(profile: profile, apiKey: key)
            return "接続できました（応答: \(reply)）"
        }
    }

    private func run(_ message: String, _ work: @escaping @Sendable (LLMProfile) async throws -> String) {
        isBusy = true
        statusMessage = message
        let profile = profile
        Task {
            do {
                statusMessage = try await work(profile)
            } catch {
                statusMessage = "できませんでした: \(error.localizedDescription)"
            }
            isBusy = false
        }
    }
}

// MARK: - Templates

private struct TemplatesSettingsTab: View {
    @EnvironmentObject private var appState: AppState
    @State private var editingTemplateID: UUID?

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("議事録のテンプレート")
                    .font(.headline)

                List(selection: $editingTemplateID) {
                    ForEach(appState.settings.templates) { template in
                        HStack {
                            Text(template.name)
                            Spacer()
                            if appState.settings.selectedTemplateID == template.id {
                                Text("標準")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .tag(template.id)
                    }
                }
                .border(.separator)

                HStack(spacing: 4) {
                    IconButton(title: "テンプレートを追加", systemImage: "plus", action: addTemplate)
                    IconButton(title: "選んだテンプレートを削除", systemImage: "minus", action: removeTemplate)
                        .disabled(editingTemplate?.isBuiltIn != false)
                }
            }
            .frame(width: 210)

            if let current = editingTemplate {
                let template = $appState.settings.templates.element(current)
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("名前").fontWeight(.medium)
                        HStack {
                            TextField("名前", text: template.name)
                                .textFieldStyle(.roundedBorder)
                            Button("標準にする") {
                                appState.settings.selectedTemplateID = template.wrappedValue.id
                            }
                            .disabled(appState.settings.selectedTemplateID == template.wrappedValue.id)
                            .help("新しい会議の議事録に、このテンプレートを使います")
                        }
                    }
                    editor("AI の役割", help: "どんな立場で、何に気を付けて書くかを伝えます。", text: template.systemPrompt)
                        .frame(height: 130)
                    editor(
                        "議事録の書き方",
                        help: "{{meeting_title}} は会議名、{{date}} は日時、{{participants}} は参加者、{{transcript}} は文字起こしに置き換わります。",
                        text: template.userPromptTemplate
                    )
                }
            }
        }
        .padding(12)
        .onAppear { editingTemplateID = appState.settings.selectedTemplateID }
        .onChange(of: appState.settings) { appState.saveSettings() }
    }

    private var editingTemplate: PromptTemplate? {
        appState.settings.templates.first { $0.id == editingTemplateID }
    }

    private func editor(_ title: String, help: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).fontWeight(.medium)
            Text(help)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: text)
                .font(.body)
                .lineSpacing(3)
                .padding(4)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                .accessibilityLabel(title)
        }
    }

    private func addTemplate() {
        let template = PromptTemplate(
            name: "新しいテンプレート",
            systemPrompt: PromptTemplates.regularMeeting.systemPrompt,
            userPromptTemplate: PromptTemplates.regularMeeting.userPromptTemplate,
            isBuiltIn: false
        )
        appState.settings.templates.append(template)
        editingTemplateID = template.id
    }

    private func removeTemplate() {
        guard let template = editingTemplate, !template.isBuiltIn else { return }
        appState.settings.templates.removeAll { $0.id == template.id }
        editingTemplateID = appState.settings.templates.first?.id
    }
}

// MARK: - Models

private struct ModelsSettingsTab: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        let required = ModelCatalog.requiredAssets(for: appState.settings)
        Form {
            Section {
                ModelSetupRow()
            }
            Section("今の設定で使うモデル") {
                ForEach(required) { ModelAssetRow(asset: $0) }
            }
            Section("ほかのモデル") {
                ForEach(ModelCatalog.allAssets.filter { !required.contains($0) }) { ModelAssetRow(asset: $0) }
            }
            Section {
                LabeledContent {
                    Button("Finder で開く") { appState.revealModelsFolderInFinder() }
                } label: {
                    SettingsLabel(
                        title: "使用中の容量: \(ModelManager.formatByteCount(appState.totalModelBytes))",
                        help: (appState.store.modelsDirectory.path as NSString).abbreviatingWithTildeInPath
                    )
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { appState.refreshModelStates() }
    }
}

private struct ModelAssetRow: View {
    @EnvironmentObject private var appState: AppState
    let asset: ModelAsset

    var body: some View {
        let state = appState.modelStates[asset.id] ?? .notInstalled
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                SettingsLabel(title: asset.name, help: asset.description)
                if case .downloading(let progress, let message) = state {
                    ProgressView(value: max(0, min(1, progress)))
                        .accessibilityLabel("ダウンロードの進み具合")
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if case .failed(let error) = state {
                    SettingsWarning(message: error)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            switch state {
            case .notInstalled, .failed:
                Text(ModelManager.formatByteCount(asset.estimatedBytes))
                    .foregroundStyle(.secondary)
                Button("ダウンロード") { appState.downloadModel(asset) }
                    .disabled(appState.isBatchDownloadingModels)
                    .accessibilityLabel("\(asset.name)のモデルをダウンロード")
            case .downloading:
                EmptyView()
            case .installed(let bytes):
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityLabel("ダウンロード済み")
                Text(ModelManager.formatByteCount(bytes))
                    .foregroundStyle(.secondary)
                IconButton(title: "\(asset.name)のモデルを削除", systemImage: "trash", role: .destructive) {
                    appState.deleteModel(asset)
                }
            }
        }
    }
}
