import SwiftUI

/// Welcome sheet for the first launch. Everything in it can also be done later.
struct OnboardingView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Text("MeetRec へようこそ")
                    .font(.largeTitle.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                Text("会議の自分の声と相手の声を録音し、この Mac の中で文字起こしします。録音した音声が外部に送られることはありません。")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            SetupChecklist()

            Label("相手の声がスピーカーからマイクに入らないよう、イヤホンやヘッドセットの使用をおすすめします。", systemImage: "headphones")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Text("あとから設定の「一般」でもう一度開けます。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("使い始める") {
                    appState.completeOnboarding()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 600)
    }
}
