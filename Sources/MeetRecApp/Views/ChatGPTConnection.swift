import MeetRecCore
import SwiftUI

/// Signs in to ChatGPT and picks one of the models the account can use.
struct ChatGPTConnection: View {
    @EnvironmentObject private var appState: AppState
    @AppStorage("hasSeenChatGPTPlanNotice") private var hasSeenNotice = false
    @Binding var model: String

    @State private var email: String?
    @State private var models: [ChatGPTModel] = []
    @State private var modelsError: String?
    @State private var signIn: Task<Void, Never>?
    @State private var message: String?
    @State private var isShowingNotice = false

    private var isSignedIn: Bool { appState.isSignedInToChatGPT }

    var body: some View {
        // The form shows each of these as a row of its own. Only the first one is always there, so it does the work.
        accountRow
            .task(id: isSignedIn) { await refresh() }
            .alert("ChatGPT のプランを使います", isPresented: $isShowingNotice) {
                Button("OK") { hasSeenNotice = true }
            } message: {
                Text("議事録を作るとき、ChatGPT のプランに含まれる利用枠かクレジットを使います。使用量と上限は ChatGPT の設定で確認できます。")
            }
        if isSignedIn {
            modelRow
            LabeledContent("使用量") {
                Link("ChatGPT の設定で確認", destination: ChatGPTClient.usageSettingsURL)
            }
        } else if email != nil, signIn == nil {
            Button("別のアカウントを使う") { startSignIn(usingAnotherAccount: true) }
        }
        if let message {
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    private var accountRow: some View {
        LabeledContent {
            if isSignedIn {
                Button("ログアウト", action: signOut)
            } else if signIn != nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Button("キャンセル") { signIn?.cancel() }
                }
            } else {
                signInButton
            }
        } label: {
            if isSignedIn {
                SettingsLabel(title: email ?? "ログイン済み", help: "ChatGPT のプランを使用中")
            } else if signIn != nil {
                SettingsLabel(title: "ブラウザでログインしてください")
            } else {
                SettingsLabel(
                    title: "ログインしていません",
                    help: email.map { "前回のアカウント: \($0)" } ?? "ChatGPT のプランに含まれる利用枠で議事録を作ります。"
                )
            }
        }
    }

    /// OpenAI asks for this label and for a black or white button.
    private var signInButton: some View {
        Button {
            startSignIn(usingAnotherAccount: false)
        } label: {
            Text("Continue with ChatGPT")
                .fontWeight(.medium)
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(.black, in: .capsule)
                .overlay(Capsule().strokeBorder(.white.opacity(0.25)))
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var modelRow: some View {
        if !models.isEmpty {
            Picker("モデル", selection: $model) {
                ForEach(models) { Text($0.name).tag($0.id) }
            }
        } else {
            LabeledContent("モデル") {
                if let modelsError {
                    HStack(spacing: 8) {
                        Text(modelsError)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("再読み込み") { Task { await refresh() } }
                    }
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        }
    }

    private func startSignIn(usingAnotherAccount: Bool) {
        message = nil
        signIn = Task {
            do {
                try await ChatGPTClient.shared.signIn(usingAnotherAccount: usingAnotherAccount) { url in
                    _ = await MainActor.run { NSWorkspace.shared.open(url) }
                }
                NSApp.activate()
                isShowingNotice = !hasSeenNotice
            } catch is CancellationError {
                // The user gave up; there is nothing to report.
            } catch {
                NSApp.activate()
                message = error.localizedDescription
            }
            signIn = nil
            email = await ChatGPTClient.shared.accountEmail()
            appState.objectWillChange.send()
        }
    }

    private func signOut() {
        message = nil
        Task {
            do {
                if try await !ChatGPTClient.shared.signOut() {
                    message = "この Mac からはログアウトしましたが、OpenAI 側の接続を解除できたか確認できませんでした。ChatGPT の設定から解除できます。"
                }
            } catch {
                message = error.localizedDescription
            }
            models = []
            appState.objectWillChange.send()
        }
    }

    private func refresh() async {
        email = await ChatGPTClient.shared.accountEmail()
        guard isSignedIn else { return }
        modelsError = nil
        do {
            let available = try await ChatGPTClient.shared.models()
            models = available
            if !available.contains(where: { $0.id == model }), let first = available.first {
                model = first.id
            }
            if available.isEmpty { modelsError = "使えるモデルがありません。" }
        } catch is CancellationError {
        } catch {
            modelsError = error.localizedDescription
            // An expired session is removed while asking for the models.
            appState.objectWillChange.send()
        }
    }
}
