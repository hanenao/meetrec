import Foundation

public enum PromptTemplates {
    public static let regularMeeting = PromptTemplate(
        id: UUID(uuidString: "22222222-2222-2222-2222-222222222201")!,
        name: "定例会議",
        systemPrompt: """
            あなたは優秀なテクニカルプロジェクトマネージャーです。
            与えられた会議の文字起こしログから、簡潔で正確な日本語の議事録を Markdown 形式で作成してください。
            文字起こしの誤変換や口語表現は文脈から自然に補完し、発言されていない事実を捏造しないでください。
            """,
        userPromptTemplate: """
            以下の会議ログから議事録を作成してください。

            - 会議名: {{meeting_title}}
            - 日時: {{date}}
            - 参加者: {{participants}}

            出力フォーマット:
            ### 1. 会議概要（3〜5行）
            ### 2. 決定事項
            - ...
            ### 3. ネクストアクション（担当・期限が分かれば記載）
            - [ ] ...
            ### 4. 主な論点・共有事項
            - ...

            ---
            ## 文字起こしログ
            {{transcript}}
            """,
        isBuiltIn: true
    )

    public static let oneOnOne = PromptTemplate(
        id: UUID(uuidString: "22222222-2222-2222-2222-222222222202")!,
        name: "1on1",
        systemPrompt: """
            あなたは 1on1 ミーティングの記録係です。
            話者の意図や心理的ニュアンスを損なわないよう配慮しつつ、振り返りに役立つ簡潔な Markdown メモを作成してください。
            """,
        userPromptTemplate: """
            以下の 1on1 ログを整理してください。

            - タイトル: {{meeting_title}}
            - 日時: {{date}}
            - 参加者: {{participants}}

            出力フォーマット:
            ### 1. 話したトピック
            - ...
            ### 2. 課題・相談事項・気づき
            - ...
            ### 3. フィードバック・合意したこと
            - ...
            ### 4. 次回までのアクション
            - [ ] ...

            ---
            ## 文字起こしログ
            {{transcript}}
            """,
        isBuiltIn: true
    )

    public static let techConsultation = PromptTemplate(
        id: UUID(uuidString: "22222222-2222-2222-2222-222222222203")!,
        name: "技術相談・設計レビュー",
        systemPrompt: """
            あなたはシニアソフトウェアエンジニアです。
            技術的な議論の背景、比較した選択肢、トレードオフ、決定した設計方針、未解決の検証項目を明確に構造化して Markdown でまとめてください。
            """,
        userPromptTemplate: """
            以下の技術相談・設計レビューの会議ログから技術メモを作成してください。

            - 会議名: {{meeting_title}}
            - 日時: {{date}}
            - 参加者: {{participants}}

            出力フォーマット:
            ### 1. 背景・解決したい課題
            ### 2. 検討案とトレードオフ
            ### 3. 決定した技術方針
            ### 4. 未解決事項・検証 TODO
            - [ ] ...

            ---
            ## 文字起こしログ
            {{transcript}}
            """,
        isBuiltIn: true
    )

    public static let builtInTemplates: [PromptTemplate] = [
        regularMeeting,
        oneOnOne,
        techConsultation,
    ]

    public static func renderTranscriptLines(for meeting: Meeting) -> String {
        meeting.segments.map { seg in
            let ts = TimeFormatting.formatTimestamp(seg.startTime)
            let name = meeting.displayName(for: seg.speakerID)
            return "[\(ts)] \(name): \(seg.text)"
        }.joined(separator: "\n")
    }

    public static func renderUserPrompt(
        template: PromptTemplate,
        meeting: Meeting
    ) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime]
        let dateStr = formatter.string(from: meeting.createdAt)
        let participants = meeting.activeSpeakers.map(\.displayName).joined(separator: ", ")
        let transcript = renderTranscriptLines(for: meeting)

        return template.userPromptTemplate
            .replacingOccurrences(of: "{{meeting_title}}", with: meeting.title)
            .replacingOccurrences(of: "{{date}}", with: dateStr)
            .replacingOccurrences(of: "{{participants}}", with: participants.isEmpty ? "不明" : participants)
            .replacingOccurrences(of: "{{transcript}}", with: transcript)
    }

    /// Generates a self-contained clipboard payload ("System instruction + User prompt + Full transcript")
    /// so users without an API key can paste directly into ChatGPT / Claude / Gemini web UI.
    public static func renderCopyablePromptBundle(
        template: PromptTemplate,
        meeting: Meeting
    ) -> String {
        let userBody = renderUserPrompt(template: template, meeting: meeting)
        let sys = template.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if sys.isEmpty {
            return userBody
        }
        return "\(sys)\n\n\(userBody)"
    }
}
