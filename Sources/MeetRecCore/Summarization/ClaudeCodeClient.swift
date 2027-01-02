import Foundation

public enum ClaudeCodeError: Error, LocalizedError, Equatable {
    case binaryNotFound
    case notSignedIn
    case outdated
    case timedOut(seconds: Int)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .binaryNotFound:
            return "claude コマンドが見つかりません。Claude Code をインストールしてください。"
        case .notSignedIn:
            return "Claude Code へのログインが必要です。ターミナルで claude auth login を実行してください。"
        case .outdated:
            return "Claude Code が古いため使えません。ターミナルで claude update を実行してください。"
        case .timedOut(let seconds):
            return "claude コマンドの応答がありませんでした（\(seconds) 秒）。設定の「AI」で待つ時間を延ばせます。"
        case .failed(let detail):
            return "claude コマンドのエラー: \(detail.prefix(400))"
        }
    }
}

/// Writes minutes with the Claude Code the user has installed and signed in to themselves.
///
/// MeetRec runs the command as it is: it neither offers the sign-in nor touches the credentials, and it leaves the
/// choice between a plan and an API key to Claude Code.
public struct ClaudeCodeClient: Sendable {
    public struct Status: Sendable, Equatable {
        public let isSignedIn: Bool
        /// How Claude Code pays for requests, in words for the user.
        public let summary: String
    }

    public init() {}

    public static func resolveBinaryURL(overridePath: String? = nil) -> URL? {
        CommandLocator.resolve("claude", overridePath: overridePath, extraDirectories: ["~/.claude/local"])
    }

    /// The transcript goes through stdin. Everything else that could act on it, such as tools, hooks and MCP servers,
    /// is off, and no copy is left in Claude Code's history.
    static func arguments(model: String, systemPrompt: String) -> [String] {
        var arguments = [
            "-p", "--output-format", "json", "--tools", "", "--safe-mode", "--strict-mcp-config", "--no-session-persistence",
        ]
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !model.isEmpty {
            arguments += ["--model", model]
        }
        let systemPrompt = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !systemPrompt.isEmpty {
            arguments += ["--system-prompt", systemPrompt]
        }
        return arguments
    }

    public func createMessage(profile: LLMProfile, systemPrompt: String, userPrompt: String) async throws -> String {
        let output = try await run(
            Self.arguments(model: profile.model, systemPrompt: systemPrompt),
            stdin: Data(userPrompt.utf8),
            overridePath: profile.claudeBinaryPathOverride,
            timeoutSeconds: max(15, profile.timeoutSeconds)
        )
        return try Self.parse(output)
    }

    public func status(overridePath: String?) async throws -> Status {
        let output = try await run(
            ["auth", "status", "--json"], stdin: nil, overridePath: overridePath, timeoutSeconds: 20)
        return try Self.parseStatus(output)
    }

    private func run(
        _ arguments: [String], stdin: Data?, overridePath: String?, timeoutSeconds: TimeInterval
    ) async throws -> AntCLIClient.CLIOutput {
        guard let binary = Self.resolveBinaryURL(overridePath: overridePath) else { throw ClaudeCodeError.binaryNotFound }
        // An empty folder, so that nothing of the user's is in reach of the command.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("meetrec-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            return try await AntCLIClient.runCLI(
                executableURL: binary, arguments: arguments, stdinData: stdin, timeoutSeconds: timeoutSeconds,
                currentDirectoryURL: folder)
        } catch AntCLIClientError.timedOut(let seconds) {
            throw ClaudeCodeError.timedOut(seconds: seconds)
        }
    }

    static func parse(_ output: AntCLIClient.CLIOutput) throws -> String {
        struct Result: Decodable {
            let is_error: Bool?  // swift-format-ignore: AlwaysUseLowerCamelCase
            let result: String?
        }
        guard let result = try? JSONDecoder().decode(Result.self, from: Data(output.stdout.utf8)) else {
            let detail = [output.stderr, output.stdout]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
            if detail?.contains("unknown option") == true { throw ClaudeCodeError.outdated }
            throw ClaudeCodeError.failed(detail ?? "code \(output.exitCode)")
        }
        let text = result.result?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // The result of a failed run is the error message, not an answer.
        guard result.is_error != true, output.exitCode == 0 else {
            let isSignInProblem = ["failed to authenticate", "not logged in", "/login", "auth login"]
                .contains { text.lowercased().contains($0) }
            throw isSignInProblem ? ClaudeCodeError.notSignedIn : ClaudeCodeError.failed(text.isEmpty ? "code \(output.exitCode)" : text)
        }
        guard !text.isEmpty else { throw LLMClientError.emptyResponse }
        return text
    }

    static func parseStatus(_ output: AntCLIClient.CLIOutput) throws -> Status {
        struct Response: Decodable {
            let loggedIn: Bool
            let authMethod: String?
            let subscriptionType: String?
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: Data(output.stdout.utf8)) else {
            throw ClaudeCodeError.outdated
        }
        guard response.loggedIn else {
            return Status(isSignedIn: false, summary: "ログインしていません。ターミナルで claude auth login を実行してください。")
        }
        switch response.authMethod {
        case "claude.ai", "oauth_token":
            let plan = response.subscriptionType.map { "（\($0.capitalized)）" } ?? ""
            return Status(isSignedIn: true, summary: "Claude のプラン\(plan)を使います。")
        case "api_key", "api_key_helper":
            return Status(isSignedIn: true, summary: "API キーでログインしています。プランではなく API の料金がかかります。")
        default:
            return Status(isSignedIn: true, summary: "Claude Code に設定された接続先を使います。")
        }
    }
}
