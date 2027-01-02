import Foundation
@testable import MeetRecCore
import os
import Security
import Testing

/// Answers like OpenAI's servers, without the network.
private final class FakeOpenAI: HTTPSessionProtocol, SecretStore, @unchecked Sendable {
    struct Call {
        let path: String
        let form: [String: String]
        let authorization: String?
        let json: [String: Any]
    }

    private let lock = NSLock()
    private var secrets: [String: String] = [:]
    private var recorded: [Call] = []
    /// Answers per path. The last one is repeated.
    private var answers: [String: [(Int, String)]] = [:]

    var calls: [Call] { lock.withLock { recorded } }
    func calls(to path: String) -> [Call] { calls.filter { $0.path == path } }
    func answer(_ path: String, _ responses: (Int, String)...) { lock.withLock { answers[path] = responses } }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let body = request.httpBody ?? Data()
        let path = request.url!.path
        let form = URLComponents(string: "?" + String(decoding: body, as: UTF8.self))?.queryItems ?? []
        let call = Call(
            path: path,
            form: Dictionary(form.map { ($0.name, $0.value ?? "") }) { $1 },
            authorization: request.value(forHTTPHeaderField: "Authorization"),
            json: (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
        )
        let (status, text) = lock.withLock {
            recorded.append(call)
            let responses = answers[path] ?? [(404, "{}")]
            if responses.count > 1 { answers[path]!.removeFirst() }
            return responses[0]
        }
        try await Task.sleep(for: .milliseconds(5))
        return (Data(text.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    func saveSecret(_ value: String, account: String) throws { lock.withLock { secrets[account] = value } }
    func loadSecret(account: String) throws -> String? { lock.withLock { secrets[account] } }
    func deleteSecret(account: String) throws { lock.withLock { secrets[account] = nil } }
}

private struct SigningKey: @unchecked Sendable {
    let key: SecKey
    let keySet: String

    init() {
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048]
        key = SecKeyCreateRandomKey(attributes as CFDictionary, nil)!
        // PKCS#1: SEQUENCE (4 bytes), INTEGER header (4) and a zero, the 256-byte modulus, INTEGER header (2), exponent.
        let der = SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(key)!, nil)! as Data
        let modulus = Data(der[9..<265]).base64URLEncoded, exponent = Data(der[267...]).base64URLEncoded
        keySet = #"{"keys":[{"kty":"RSA","kid":"k1","n":"\#(modulus)","e":"\#(exponent)"}]}"#
    }

    func token(_ claims: [String: Any], header: String = #"{"alg":"RS256","kid":"k1"}"#) -> String {
        let payload = try! JSONSerialization.data(withJSONObject: claims)
        let signed = Data(header.utf8).base64URLEncoded + "." + payload.base64URLEncoded
        let signature = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data(signed.utf8) as CFData, nil)! as Data
        return signed + "." + signature.base64URLEncoded
    }
}

@Suite("ChatGPT Plan Tests")
struct ChatGPTClientTests {
    private static let tokenPath = "/api/accounts/oauth/token"
    private static let revokePath = "/api/accounts/oauth/revoke"
    private static let allScopes = "openid email offline_access resource.invoke chatgpt.tokens.use.direct"
    private static let signingKey = SigningKey()

    private let server = FakeOpenAI()

    private func makeClient() -> ChatGPTClient {
        ChatGPTClient(secretStore: server, session: server, retryDelays: [.milliseconds(1), .milliseconds(1)])
    }

    private func signedIn(expiresIn: TimeInterval = 3600) throws -> ChatGPTClient {
        try server.saveSecret(
            #"{"hostID":"urn:uuid:h","clientID":"oaiapp_1","subject":"user-1","email":"a+b@example.com","needsConsent":false}"#,
            account: ChatGPTClient.registrationSecretAccount)
        let tokens = ChatGPTClient.Tokens(
            accessToken: "access-1", refreshToken: "refresh-1", expiresAt: Date().addingTimeInterval(expiresIn))
        try server.saveSecret(
            String(decoding: JSONEncoder().encode(tokens), as: UTF8.self), account: ChatGPTClient.tokensSecretAccount)
        return makeClient()
    }

    private func query(_ url: URL) -> [String: String] {
        Dictionary(URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") }) { $1 }
    }

    /// Plays the browser: OpenAI's page redirects to MeetRec, whose token request is then answered.
    private func signIn(
        _ client: ChatGPTClient, another: Bool = false, subject: String = "user-1", scope: String = allScopes,
        nonce: String? = nil, callback: String = "code=c1&client_id=oaiapp_1"
    ) async throws -> [String: String] {
        let opened = OSAllocatedUnfairLock(initialState: [String: String]())
        let server = server
        server.answer("/.well-known/jwks.json", (200, Self.signingKey.keySet))
        try await client.signIn(usingAnotherAccount: another, timeout: .seconds(10)) { url in
            let query = query(url)
            opened.withLock { $0 = query }
            let token = Self.signingKey.token([
                "iss": "https://auth.openai.com", "aud": "oaiapp_1", "sub": subject, "email": "a+b@example.com",
                "nonce": nonce ?? query["nonce"]!, "exp": Date().timeIntervalSince1970 + 600,
            ])
            server.answer(
                Self.tokenPath,
                (200, #"{"access_token":"access-1","refresh_token":"refresh-1","id_token":"\#(token)","expires_in":3600,"scope":"\#(scope)"}"#))
            let base = query["redirect_uri"]!
            Task.detached {
                // Requests that do not belong to this sign-in must not end it.
                let stray = try await URLSession.shared.data(from: URL(string: "\(base)?code=evil&state=wrong")!)
                #expect((stray.1 as? HTTPURLResponse)?.statusCode == 404)
                _ = try await URLSession.shared.data(from: URL(string: "\(base)?\(callback)&state=\(query["state"]!)")!)
            }
        }
        return opened.withLock { $0 }
    }

    @Test("Signing in registers this Mac and keeps the tokens in the secret store")
    func signsIn() async throws {
        let client = makeClient()
        let query = try await signIn(client)
        #expect(query["client_id"] == "dynamic_agent_client")
        #expect(query["agent_name_hint"] == "MeetRec")
        #expect(query["ext_agent_host_id"]?.hasPrefix("urn:uuid:") == true)
        #expect(query["redirect_uri"]?.hasPrefix("http://127.0.0.1:") == true)
        #expect(query["code_challenge_method"] == "S256")

        let exchange = try #require(server.calls(to: Self.tokenPath).first)
        #expect(exchange.form["client_id"] == "oaiapp_1")
        #expect(exchange.form["code"] == "c1")
        #expect(exchange.form["redirect_uri"] == query["redirect_uri"])
        #expect(try server.loadSecret(account: ChatGPTClient.tokensSecretAccount)?.contains("access-1") == true)
        #expect(await client.accountEmail() == "a+b@example.com")
    }

    @Test("Signing in again after signing out reuses the registration")
    func signsInAgain() async throws {
        let client = makeClient()
        let first = try await signIn(client)
        server.answer(Self.revokePath, (503, ""), (200, ""))
        #expect(try await client.signOut())
        #expect(server.calls(to: Self.revokePath).last?.form["token"] == "refresh-1")
        #expect(try server.loadSecret(account: ChatGPTClient.tokensSecretAccount) == nil)

        let second = try await signIn(client, callback: "code=c2")
        #expect(second["client_id"] == "oaiapp_1")
        #expect(second["login_hint"] == "a+b@example.com")
        #expect(second["agent_name_hint"] == nil)
        #expect(second["ext_agent_host_id"] == first["ext_agent_host_id"])

        let other = try await signIn(client, another: true, subject: "user-2")
        #expect(other["client_id"] == "dynamic_agent_client")
        #expect(other["ext_agent_host_id"] == first["ext_agent_host_id"])
    }

    @Test("A sign-in that cannot be trusted or does not allow the plan leaves no tokens")
    func rejectsBadSignIns() async throws {
        server.answer(Self.revokePath, (200, ""))
        await #expect(throws: ChatGPTError.self) { try await signIn(makeClient(), nonce: "other") }
        await #expect(throws: ChatGPTError.signInDenied) { try await signIn(makeClient(), callback: "error=access_denied") }
        await #expect(throws: ChatGPTError.planUseNotAllowed) { try await signIn(makeClient(), scope: "openid email") }
        #expect(server.calls(to: Self.revokePath).count == 1)
        #expect(try server.loadSecret(account: ChatGPTClient.tokensSecretAccount) == nil)
        // The next attempt asks for the permission again, and still refuses a different person.
        await #expect(throws: ChatGPTError.self) { try await signIn(makeClient(), subject: "user-2") }
        let query = try await signIn(makeClient())
        #expect(query["prompt"] == "consent")
    }

    @Test("Giving up the sign-in ends it at once")
    func cancelsSignIn() async throws {
        let client = makeClient()
        let task = Task { try await client.signIn { _ in } }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        await #expect(throws: ChatGPTError.signInTimedOut) { try await client.signIn(timeout: .milliseconds(50)) { _ in } }
    }

    private static let answer = """
        event: response.output_text.delta
        data: {"type":"response.output_text.delta","delta":"確認します"}

        data: {"type":"response.output_item.done","item":{"type":"message","phase":"commentary","content":[{"type":"output_text","text":"確認します"}]}}

        data: {"type":"response.output_item.done","item":{"type":"message","phase":"final_answer","content":[{"type":"output_text","text":"## 概要"}]}}

        data: {"type":"response.completed","response":{}}


        """

    @Test("Minutes are requested the way plan usage requires and read from the event stream")
    func createsMessage() async throws {
        let client = try signedIn()
        server.answer("/v1/responses", (503, ""), (200, Self.answer))
        let text = try await client.createMessage(model: "m", systemPrompt: "S", userPrompt: "U", timeoutSeconds: 30)
        #expect(text == "## 概要")
        let call = try #require(server.calls(to: "/v1/responses").last)
        #expect(call.authorization == "Bearer access-1")
        #expect(call.json["store"] as? Bool == false)
        #expect(call.json["stream"] as? Bool == true)
        #expect(call.json["instructions"] as? String == "S")
        #expect(Set(call.json.keys) == ["model", "input", "instructions", "store", "stream"])
    }

    @Test("An expired token is renewed once, also for simultaneous requests")
    func renewsToken() async throws {
        let client = try signedIn(expiresIn: 10)
        server.answer(Self.tokenPath, (200, #"{"access_token":"access-2","refresh_token":"refresh-2","expires_in":3600}"#))
        server.answer("/v1/models", (200, #"{"models":[{"slug":"a","display_name":"A","visibility":"list"},{"slug":"b","visibility":"hide"}]}"#))
        async let first = client.models()
        async let second = client.models()
        #expect(try await first == [ChatGPTModel(id: "a", name: "A")])
        _ = try await second
        #expect(server.calls(to: Self.tokenPath).map { $0.form["refresh_token"] } == ["refresh-1"])
        #expect(server.calls(to: "/v1/models").allSatisfy { $0.authorization == "Bearer access-2" })
        #expect(try server.loadSecret(account: ChatGPTClient.tokensSecretAccount)?.contains("refresh-2") == true)
    }

    @Test("A revoked session asks for a new sign-in, a temporary failure does not")
    func handlesRenewalFailures() async throws {
        let client = try signedIn()
        server.answer("/v1/models", (401, #"{"detail":"no"}"#))
        server.answer(Self.tokenPath, (500, ""), (400, #"{"error":"invalid_grant"}"#))
        await #expect(throws: ChatGPTError.requestFailed(status: 500, message: "")) { try await client.models() }
        #expect(try server.loadSecret(account: ChatGPTClient.tokensSecretAccount) != nil)
        await #expect(throws: ChatGPTError.notSignedIn) { try await client.models() }
        #expect(try server.loadSecret(account: ChatGPTClient.tokensSecretAccount) == nil)
    }

    @Test("Limits and broken streams are reported, never taken for an answer")
    func reportsFailures() async throws {
        let client = try signedIn()
        let limit = #"{"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"limit"}}"#
        server.answer("/v1/responses", (429, limit), (200, "data: {\"type\":\"response.failed\",\"response\":\(limit)}\n\n"))
        for _ in 0..<2 {
            await #expect(throws: ChatGPTError.usageLimitReached) {
                try await client.createMessage(model: "m", systemPrompt: "", userPrompt: "U", timeoutSeconds: 30)
            }
        }
        #expect(ChatGPTClient.isUsageLimitMessage("「定例」: \(ChatGPTError.usageLimitReached.localizedDescription)"))
        #expect(!ChatGPTClient.isUsageLimitMessage(ChatGPTError.interrupted.localizedDescription))

        let cut = Self.answer.replacingOccurrences(of: "response.completed", with: "response.in_progress")
        #expect(throws: ChatGPTError.interrupted) { try ChatGPTClient.text(fromEventStream: Data(cut.utf8)) }
    }

    @Test("ID tokens are accepted only from the right issuer, for this app and before they expire")
    func verifiesIDTokens() throws {
        let key = Self.signingKey
        let good: [String: Any] = ["iss": "i", "aud": ["c"], "sub": "s", "nonce": "n", "exp": 1000]
        func verify(_ token: String) throws -> IDTokenVerifier.Claims {
            try IDTokenVerifier.verify(
                token, keySet: Data(key.keySet.utf8), issuer: "i", audience: "c", nonce: "n", now: Date(timeIntervalSince1970: 900))
        }
        #expect(try verify(key.token(good)) == .init(subject: "s", email: nil))
        for (change, failure) in [
            (["iss": "x"], .wrongIssuer), (["aud": "x"], .wrongAudience), (["aud": ["c", "x"]], .wrongAudience),
            (["exp": 800], .expired), (["nonce": "x"], .wrongNonce),
        ] as [([String: Any], IDTokenVerifier.Failure)] {
            #expect(throws: failure) { try verify(key.token(good.merging(change) { $1 })) }
        }
        #expect(throws: IDTokenVerifier.Failure.malformed) { try verify(key.token(good, header: #"{"alg":"none","kid":"k1"}"#)) }
        #expect(throws: IDTokenVerifier.Failure.badSignature) {
            let parts = key.token(good).split(separator: "."), other = key.token(["sub": "x"]).split(separator: ".")
            return try verify("\(parts[0]).\(other[1]).\(parts[2])")
        }
        #expect(throws: IDTokenVerifier.Failure.unknownKey) { try verify(key.token(good, header: #"{"alg":"RS256","kid":"k2"}"#)) }
    }
}

@Suite("Claude Code Tests")
struct ClaudeCodeClientTests {
    private func output(_ stdout: String, exitCode: Int32 = 0, stderr: String = "") -> AntCLIClient.CLIOutput {
        .init(exitCode: exitCode, stdout: stdout, stderr: stderr)
    }

    @Test("The command gets the transcript on stdin and runs without tools, in an empty folder")
    func runsCommand() async throws {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("claude-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: script) }
        try Data(
            """
            #!/bin/sh
            input=$(cat); printf '{"type":"result","is_error":false,"result":"%s|%s|%s"}' "$input" "$(ls -A | wc -l | tr -d ' ')" "$*"
            """.utf8
        ).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        var profile = LLMProfile.claudeCode()
        profile.claudeBinaryPathOverride = script.path
        let reply = try await ClaudeCodeClient().createMessage(profile: profile, systemPrompt: "S", userPrompt: "U")
        #expect(
            reply
                == "U|0|-p --output-format json --tools  --safe-mode --strict-mcp-config --no-session-persistence --model sonnet --system-prompt S"
        )
    }

    @Test("Error messages are not taken for minutes")
    func parsesFailures() throws {
        #expect(try ClaudeCodeClient.parse(output(#"{"is_error":false,"result":" ok "}"#)) == "ok")
        let signIn = #"{"is_error":true,"result":"Failed to authenticate: run `claude auth login`"}"#
        #expect(throws: ClaudeCodeError.notSignedIn) { try ClaudeCodeClient.parse(output(signIn, exitCode: 1)) }
        #expect(throws: ClaudeCodeError.failed("limit reached")) {
            try ClaudeCodeClient.parse(output(#"{"is_error":true,"result":"limit reached"}"#, exitCode: 1))
        }
        #expect(throws: ClaudeCodeError.outdated) {
            try ClaudeCodeClient.parse(output("", exitCode: 1, stderr: "error: unknown option '--safe-mode'"))
        }
        #expect(throws: LLMClientError.self) { try ClaudeCodeClient.parse(output(#"{"is_error":false,"result":""}"#)) }
    }

    @Test("The sign-in status tells a plan from an API key")
    func parsesStatus() throws {
        let plan = try ClaudeCodeClient.parseStatus(output(#"{"loggedIn":true,"authMethod":"claude.ai","subscriptionType":"max"}"#))
        #expect(plan == .init(isSignedIn: true, summary: "Claude のプラン（Max）を使います。"))
        let key = try ClaudeCodeClient.parseStatus(output(#"{"loggedIn":true,"authMethod":"api_key"}"#))
        #expect(key.summary.contains("API の料金"))
        #expect(try !ClaudeCodeClient.parseStatus(output(#"{"loggedIn":false,"authMethod":"none"}"#, exitCode: 1)).isSignedIn)
    }

    @Test("Plan logins are offered only for the matching company and need no API key")
    func profiles() throws {
        #expect(LLMProfile.chatGPTPlan().supportedProviderTypes == [.chatGPTPlan, .openAICompatible])
        #expect(LLMProfile.claudeCode().supportedProviderTypes == [.claudeCode, .anthropicAntCLI, .anthropic])
        for profile in [LLMProfile.chatGPTPlan(), .claudeCode()] {
            #expect(!profile.isLocal)
            #expect(!profile.requiresAPIKey)
            #expect(try JSONDecoder().decode(LLMProfile.self, from: JSONEncoder().encode(profile)) == profile)
        }
    }
}
