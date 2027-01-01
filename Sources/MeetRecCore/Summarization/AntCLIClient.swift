import Foundation
import os

public enum AntCLIClientError: Error, LocalizedError {
    case binaryNotFound
    case processFailed(exitCode: Int32, stderr: String)
    case timedOut(seconds: Int)

    public var errorDescription: String? {
        switch self {
        case .binaryNotFound:
            return "ant コマンドが見つかりません。ターミナルで `brew install anthropics/tap/ant` を実行してから、設定の「AI」でログインしてください。"
        case .processFailed(let code, let stderr):
            let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().contains("auth") || trimmed.lowercased().contains("login") || trimmed.lowercased().contains("credential") {
                return "ログインが必要です (code: \(code))。設定の「AI」で「ブラウザでログイン」を押してください。\n\(trimmed)"
            }
            return "ant コマンドのエラー (code: \(code))。\(trimmed.isEmpty ? "" : "\n\(trimmed)")"
        case .timedOut(let sec):
            return "ant コマンドの応答がありませんでした（\(sec) 秒）。"
        }
    }
}

public enum AntBinaryLocator {
    public static func resolveBinaryURL(overridePath: String? = nil) -> URL? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let overridePath, !overridePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            candidates.append((overridePath as NSString).expandingTildeInPath)
        }
        candidates.append("/opt/homebrew/bin/ant")
        candidates.append("/usr/local/bin/ant")
        candidates.append((NSHomeDirectory() as NSString).appendingPathComponent(".local/bin/ant"))

        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                candidates.append(String(dir) + "/ant")
            }
        }

        for path in candidates {
            if fm.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }
}

/// Invokes Anthropic's official `ant` CLI (`ant messages create`) using the user's `ant auth login` credentials.
/// Request bodies are piped over stdin as JSON to handle arbitrarily long meeting transcripts cleanly.
public struct AntCLIClient: Sendable {
    public init() {}

    public static func buildArguments(profile: LLMProfile) -> [String] {
        var args: [String] = ["--format", "json", "--no-color"]
        if let antProfile = profile.antProfileName?.trimmingCharacters(in: .whitespacesAndNewlines),
            !antProfile.isEmpty
        {
            args.append(contentsOf: ["--profile", antProfile])
        }
        args.append(contentsOf: ["messages", "create"])
        return args
    }

    public static func buildStdinPayload(
        profile: LLMProfile,
        systemPrompt: String,
        userPrompt: String,
        maxTokensOverride: Int? = nil
    ) throws -> Data {
        var payload: [String: Any] = [
            "model": profile.model,
            "max_tokens": max(64, maxTokensOverride ?? profile.maxTokens),
            "messages": [
                ["role": "user", "content": userPrompt]
            ],
        ]
        let cleanSystem = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanSystem.isEmpty {
            payload["system"] = cleanSystem
        }
        return try JSONSerialization.data(withJSONObject: payload, options: [])
    }

    public func createMessage(
        profile: LLMProfile,
        systemPrompt: String,
        userPrompt: String,
        maxTokensOverride: Int? = nil
    ) async throws -> String {
        guard let binaryURL = AntBinaryLocator.resolveBinaryURL(overridePath: profile.antBinaryPathOverride) else {
            throw AntCLIClientError.binaryNotFound
        }

        let args = Self.buildArguments(profile: profile)
        let stdinData = try Self.buildStdinPayload(
            profile: profile,
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            maxTokensOverride: maxTokensOverride
        )

        let result = try await Self.runCLI(
            executableURL: binaryURL,
            arguments: args,
            stdinData: stdinData,
            timeoutSeconds: max(15, profile.timeoutSeconds)
        )

        guard result.exitCode == 0 else {
            let detail = result.stderr.isEmpty ? result.stdout : result.stderr
            throw AntCLIClientError.processFailed(exitCode: result.exitCode, stderr: detail)
        }

        let rawData = Data(result.stdout.utf8)
        let content = try OpenAICompatibleClient.extractContent(from: rawData, providerType: .anthropic)
        let stripped = OpenAICompatibleClient.stripThinkTags(content).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else {
            throw LLMClientError.emptyResponse
        }
        return stripped
    }

    public func checkAuthStatus(profile: LLMProfile) async throws -> String {
        guard let binaryURL = AntBinaryLocator.resolveBinaryURL(overridePath: profile.antBinaryPathOverride) else {
            throw AntCLIClientError.binaryNotFound
        }
        var args: [String] = ["--no-color"]
        if let antProfile = profile.antProfileName?.trimmingCharacters(in: .whitespacesAndNewlines),
            !antProfile.isEmpty
        {
            args.append(contentsOf: ["--profile", antProfile])
        }
        args.append(contentsOf: ["auth", "status"])

        let result = try await Self.runCLI(
            executableURL: binaryURL,
            arguments: args,
            stdinData: nil,
            timeoutSeconds: 20
        )
        let combined = [result.stdout, result.stderr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

        if result.exitCode == 0 {
            return combined.isEmpty ? "認証済み" : combined
        }
        throw AntCLIClientError.processFailed(exitCode: result.exitCode, stderr: combined)
    }

    public func runBrowserLogin(profile: LLMProfile) async throws -> String {
        guard let binaryURL = AntBinaryLocator.resolveBinaryURL(overridePath: profile.antBinaryPathOverride) else {
            throw AntCLIClientError.binaryNotFound
        }
        var args: [String] = ["--no-color"]
        if let antProfile = profile.antProfileName?.trimmingCharacters(in: .whitespacesAndNewlines),
            !antProfile.isEmpty
        {
            args.append(contentsOf: ["--profile", antProfile])
        }
        args.append(contentsOf: ["auth", "login"])

        let result = try await Self.runCLI(
            executableURL: binaryURL,
            arguments: args,
            stdinData: nil,
            timeoutSeconds: 180
        )
        let combined = [result.stdout, result.stderr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

        guard result.exitCode == 0 else {
            throw AntCLIClientError.processFailed(exitCode: result.exitCode, stderr: combined)
        }
        return combined.isEmpty ? "ant ログインが完了しました。" : combined
    }

    public struct CLIOutput: Sendable {
        public let exitCode: Int32
        public let stdout: String
        public let stderr: String
    }

    public static func runCLI(
        executableURL: URL,
        arguments: [String],
        stdinData: Data?,
        timeoutSeconds: TimeInterval
    ) async throws -> CLIOutput {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = executableURL
            process.arguments = arguments

            // Ensure Homebrew paths are present even when launched as a Finder / Dock .app bundle
            var env = ProcessInfo.processInfo.environment
            let existingPath = env["PATH"] ?? "/usr/bin:/bin"
            if !existingPath.contains("/opt/homebrew/bin") {
                env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(existingPath)"
            }
            process.environment = env

            let stdinPipe = Pipe()
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            if stdinData != nil {
                process.standardInput = stdinPipe
            }
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            let stdoutLock = OSAllocatedUnfairLock(initialState: Data())
            let stderrLock = OSAllocatedUnfairLock(initialState: Data())
            let resumedLock = OSAllocatedUnfairLock(initialState: false)

            stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if !chunk.isEmpty {
                    stdoutLock.withLock { $0.append(chunk) }
                }
            }
            stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if !chunk.isEmpty {
                    stderrLock.withLock { $0.append(chunk) }
                }
            }

            let timeoutTimer = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
            timeoutTimer.schedule(deadline: .now() + timeoutSeconds)
            timeoutTimer.setEventHandler {
                let shouldResume = resumedLock.withLock { already -> Bool in
                    if already { return false }
                    already = true
                    return true
                }
                guard shouldResume else { return }
                if process.isRunning {
                    process.terminate()
                }
                continuation.resume(throwing: AntCLIClientError.timedOut(seconds: Int(timeoutSeconds)))
            }
            timeoutTimer.resume()

            process.terminationHandler = { proc in
                timeoutTimer.cancel()
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil

                let remOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                let remErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                let finalOut = stdoutLock.withLock { buf -> Data in
                    buf.append(remOut)
                    return buf
                }
                let finalErr = stderrLock.withLock { buf -> Data in
                    buf.append(remErr)
                    return buf
                }

                let shouldResume = resumedLock.withLock { already -> Bool in
                    if already { return false }
                    already = true
                    return true
                }
                guard shouldResume else { return }

                continuation.resume(
                    returning: CLIOutput(
                        exitCode: proc.terminationStatus,
                        stdout: String(data: finalOut, encoding: .utf8) ?? "",
                        stderr: String(data: finalErr, encoding: .utf8) ?? ""
                    ))
            }

            do {
                try process.run()
                if let stdinData {
                    let writer = stdinPipe.fileHandleForWriting
                    // If the CLI exits before reading everything (e.g. auth error), fail with EPIPE
                    // instead of letting SIGPIPE terminate the whole app.
                    _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
                    // Blocks until the child drains the pipe, so keep it off the caller's thread.
                    DispatchQueue.global(qos: .userInitiated).async {
                        // A write error is not reported here: the exit code and stderr tell the actual reason.
                        try? writer.write(contentsOf: stdinData)
                        try? writer.close()
                    }
                }
            } catch {
                timeoutTimer.cancel()
                let shouldResume = resumedLock.withLock { already -> Bool in
                    if already { return false }
                    already = true
                    return true
                }
                if shouldResume {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
