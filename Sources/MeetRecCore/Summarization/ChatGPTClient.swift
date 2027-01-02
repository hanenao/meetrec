import CryptoKit
import Foundation

public enum ChatGPTError: Error, LocalizedError, Equatable {
    case notSignedIn
    case signInDenied
    case signInTimedOut
    case signInFailed(String)
    case planUseNotAllowed
    case notEligible
    case usageLimitReached
    case unavailable
    case interrupted
    case requestFailed(status: Int, message: String)

    public var errorDescription: String? {
        switch self {
        case .notSignedIn:
            return "ChatGPT へのログインが必要です。設定の「AI」でログインしてください。"
        case .signInDenied:
            return "ChatGPT のログインが許可されませんでした。"
        case .signInTimedOut:
            return "時間内にログインが終わりませんでした。もう一度お試しください。"
        case .signInFailed(let detail):
            return "ChatGPT にログインできませんでした: \(detail)"
        case .planUseNotAllowed:
            return "ChatGPT のプランを使うことが許可されていません。もう一度ログインして、プランの利用を許可してください。"
        case .notEligible:
            return "この ChatGPT アカウントまたはワークスペースでは、ほかのアプリでプランを使えません。"
        case .usageLimitReached:
            return "ChatGPT の使用量の上限に達しました。ChatGPT の設定で、プランとこのアプリの上限を確認してください。"
        case .unavailable:
            return "ChatGPT を一時的に利用できません。しばらくしてからもう一度お試しください。"
        case .interrupted:
            return "ChatGPT の応答が途中で切れました。もう一度お試しください。"
        case .requestFailed(let status, let message):
            return "ChatGPT のエラー (HTTP \(status)): \(message.prefix(400))"
        }
    }
}

public struct ChatGPTModel: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
}

/// Writes minutes with the user's own ChatGPT plan through "Sign in with ChatGPT" for open-source apps.
/// https://developers.openai.com/siwc/token-sharing-open-source
public actor ChatGPTClient {
    public static let shared = ChatGPTClient()
    public static let usageSettingsURL = URL(string: "https://chatgpt.com/settings/usage")!

    /// Whether an error message, which meetings keep as plain text, is about the limit that can be changed there.
    public static func isUsageLimitMessage(_ message: String) -> Bool {
        message.contains(ChatGPTError.usageLimitReached.localizedDescription)
    }

    /// Exists in the secret store exactly while the user is signed in.
    public static let tokensSecretAccount = "chatgpt-tokens"
    static let registrationSecretAccount = "chatgpt-registration"

    private static let appName = "MeetRec"
    private static let issuer = "https://auth.openai.com"
    private static let authorizeURL = "https://auth.openai.com/api/accounts/authorize"
    private static let tokenURL = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!
    private static let revokeURL = URL(string: "https://auth.openai.com/api/accounts/oauth/revoke")!
    private static let keySetURL = URL(string: "https://auth.openai.com/.well-known/jwks.json")!
    private static let apiBaseURL = "https://api.openai.com/v1"
    private static let firstSignInClientID = "dynamic_agent_client"
    private static let planScope = "chatgpt.tokens.use.direct"
    private static let scopes = "openid profile email offline_access resource.invoke \(planScope)"
    private static let callbackPath = "/auth/callback"

    /// Identifies this installation and the account it was registered for. Kept after signing out, as OpenAI asks.
    struct Registration: Codable, Equatable {
        var hostID: String
        var clientID: String?
        var subject: String?
        var email: String?
        /// The user signed in without allowing the use of the plan, so the next sign-in has to ask again.
        var needsConsent = false
    }

    struct Tokens: Codable, Equatable {
        var accessToken: String
        var refreshToken: String
        var expiresAt: Date
    }

    private struct TokenResponse: Decodable {
        let access_token: String  // swift-format-ignore: AlwaysUseLowerCamelCase
        let refresh_token: String?  // swift-format-ignore: AlwaysUseLowerCamelCase
        let id_token: String?  // swift-format-ignore: AlwaysUseLowerCamelCase
        let expires_in: Double?  // swift-format-ignore: AlwaysUseLowerCamelCase
        let scope: String?
    }

    private let secretStore: any SecretStore
    private let session: any HTTPSessionProtocol
    private let retryDelays: [Duration]
    private let now: @Sendable () -> Date

    /// Kept in memory so the keychain is read once and not for every request.
    private var tokens: Tokens?
    private var refreshTask: Task<String, any Error>?

    public init(
        secretStore: any SecretStore = KeychainStore(),
        session: any HTTPSessionProtocol = URLSession.shared,
        retryDelays: [Duration] = [.seconds(1), .seconds(3)],
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.secretStore = secretStore
        self.session = session
        self.retryDelays = retryDelays
        self.now = now
    }

    // MARK: - Account

    /// The account of the current or the previous sign-in.
    public func accountEmail() -> String? {
        (try? loadRegistration())?.email
    }

    /// Opens the browser and waits until the user has finished there. Cancel the task to give up.
    /// - Parameter usingAnotherAccount: Forget the previous account instead of signing in to it again.
    public func signIn(
        usingAnotherAccount: Bool = false,
        timeout: Duration = .seconds(600),
        openURL: @Sendable (URL) async -> Void
    ) async throws {
        var registration = try loadRegistration() ?? Registration(hostID: "urn:uuid:\(UUID().uuidString.lowercased())")
        if usingAnotherAccount {
            registration = Registration(hostID: registration.hostID)
        }
        try save(registration, account: Self.registrationSecretAccount)

        let state = Self.randomToken()
        let nonce = Self.randomToken()
        let verifier = Self.randomToken()
        let server = try await LoopbackCallbackServer.start(path: Self.callbackPath, expectedState: state)
        defer { server.stop() }
        let redirectURI = server.callbackURL

        await openURL(
            Self.authorizationURL(
                registration: registration, redirectURI: redirectURI, state: state, nonce: nonce, verifier: verifier))
        let callback = try await server.waitForCallback(timeout: timeout)

        if let issuer = callback["iss"], issuer != Self.issuer {
            throw ChatGPTError.signInFailed("発行元が一致しません。")
        }
        if let error = callback["error"] {
            throw error == "access_denied"
                ? ChatGPTError.signInDenied : ChatGPTError.signInFailed(callback["error_description"] ?? error)
        }
        let issuedClientID = callback["client_id"]
        if let known = registration.clientID, let issuedClientID, issuedClientID != known {
            throw ChatGPTError.signInFailed("登録済みのアカウントと一致しません。")
        }
        guard let code = callback["code"], let clientID = registration.clientID ?? issuedClientID,
            clientID != Self.firstSignInClientID
        else {
            throw ChatGPTError.signInFailed("登録が完了しませんでした。")
        }

        let (data, http) = try await postForm(
            Self.tokenURL,
            [
                ("grant_type", "authorization_code"), ("client_id", clientID), ("code", code),
                ("code_verifier", verifier), ("redirect_uri", redirectURI), ("resource", Self.apiBaseURL),
            ])
        guard http.statusCode == 200 else {
            throw ChatGPTError.signInFailed(Self.errorDetail(in: data).text ?? "HTTP \(http.statusCode)")
        }
        let response = try Self.decode(TokenResponse.self, from: data)
        guard let idToken = response.id_token, let refreshToken = response.refresh_token else {
            throw ChatGPTError.signInFailed("必要な情報が返されませんでした。")
        }

        let (keySet, _) = try await send(URLRequest(url: Self.keySetURL, timeoutInterval: 30))
        let claims: IDTokenVerifier.Claims
        do {
            claims = try IDTokenVerifier.verify(
                idToken, keySet: keySet, issuer: Self.issuer, audience: clientID, nonce: nonce, now: now())
        } catch {
            throw ChatGPTError.signInFailed("本人確認の情報が正しくありません（\(error)）。")
        }
        if let subject = registration.subject, subject != claims.subject {
            throw ChatGPTError.signInFailed("前回と違うアカウントです。「別のアカウントを使う」からログインしてください。")
        }

        registration.clientID = clientID
        registration.subject = claims.subject
        registration.email = claims.email
        let isPlanAllowed = (response.scope ?? "").split(separator: " ").contains(Substring(Self.planScope))
        registration.needsConsent = !isPlanAllowed
        try save(registration, account: Self.registrationSecretAccount)
        guard isPlanAllowed else {
            _ = await revoke(refreshToken: refreshToken, clientID: clientID)
            throw ChatGPTError.planUseNotAllowed
        }
        try saveTokens(
            Tokens(
                accessToken: response.access_token,
                refreshToken: refreshToken,
                expiresAt: now().addingTimeInterval(response.expires_in ?? 3600)
            ))
    }

    /// - Returns: Whether OpenAI confirmed that the session has ended. The tokens are gone from this Mac either way.
    public func signOut() async throws -> Bool {
        let tokens = try loadTokens()
        let clientID = try loadRegistration()?.clientID
        try deleteTokens()
        guard let tokens, let clientID else { return true }
        return await revoke(refreshToken: tokens.refreshToken, clientID: clientID)
    }

    // MARK: - Requests

    /// The models this account can use, in the order OpenAI recommends.
    public func models() async throws -> [ChatGPTModel] {
        struct Response: Decodable {
            struct Model: Decodable {
                let slug: String
                let display_name: String?  // swift-format-ignore: AlwaysUseLowerCamelCase
                let visibility: String?
            }
            let models: [Model]
        }
        let data = try await authorized(URLRequest(url: URL(string: "\(Self.apiBaseURL)/models")!, timeoutInterval: 30))
        return try Self.decode(Response.self, from: data).models
            .filter { $0.visibility == "list" }
            .map { ChatGPTModel(id: $0.slug, name: $0.display_name ?? $0.slug) }
    }

    public func createMessage(
        model: String,
        systemPrompt: String,
        userPrompt: String,
        timeoutSeconds: TimeInterval
    ) async throws -> String {
        var model = model
        if model.isEmpty {
            guard let recommended = try await models().first else { throw ChatGPTError.notEligible }
            model = recommended.id
        }
        var payload: [String: Any] = [
            "model": model,
            "input": [["role": "user", "content": userPrompt]],
            // Both values are required when a ChatGPT plan pays for the request.
            "store": false,
            "stream": true,
        ]
        let instructions = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !instructions.isEmpty {
            payload["instructions"] = instructions
        }
        var request = URLRequest(url: URL(string: "\(Self.apiBaseURL)/responses")!, timeoutInterval: max(15, timeoutSeconds))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        return try Self.text(fromEventStream: try await authorized(request))
    }

    private func authorized(_ request: URLRequest) async throws -> Data {
        var request = request
        var token = try await accessToken()
        var hasRenewed = false
        var delays = retryDelays[...]
        while true {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, http) = try await send(request)
            switch http.statusCode {
            case 200:
                return data
            case 401 where !hasRenewed:
                hasRenewed = true
                token = try await accessToken(replacing: token)
            case 503 where !delays.isEmpty:
                try await Task.sleep(for: delays.removeFirst())
            default:
                throw Self.error(status: http.statusCode, body: data)
            }
        }
    }

    // MARK: - Tokens

    /// - Parameter rejected: A token the server did not accept even though it has not expired.
    private func accessToken(replacing rejected: String? = nil) async throws -> String {
        guard let tokens = try loadTokens() else { throw ChatGPTError.notSignedIn }
        if tokens.accessToken != rejected, tokens.expiresAt > now().addingTimeInterval(60) {
            return tokens.accessToken
        }
        // A refresh token works only once, so simultaneous requests have to share one renewal.
        if let refreshTask { return try await refreshTask.value }
        let task = Task { try await renew(tokens) }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value
    }

    private func renew(_ old: Tokens) async throws -> String {
        guard let clientID = try loadRegistration()?.clientID else { throw ChatGPTError.notSignedIn }
        let (data, http) = try await postForm(
            Self.tokenURL,
            [
                ("grant_type", "refresh_token"), ("client_id", clientID), ("refresh_token", old.refreshToken),
                ("resource", Self.apiBaseURL),
            ])
        // The user may have signed out in the meantime.
        guard try loadTokens() == old else { throw ChatGPTError.notSignedIn }
        guard http.statusCode == 200 else {
            let detail = Self.errorDetail(in: data)
            let unusable: Set = [
                "invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
                "refresh_token_invalidated", "refresh_token_reused",
            ]
            if let code = detail.code, unusable.contains(code) {
                try deleteTokens()
                throw ChatGPTError.notSignedIn
            }
            throw Self.error(status: http.statusCode, body: data)
        }
        let response = try Self.decode(TokenResponse.self, from: data)
        let renewed = Tokens(
            accessToken: response.access_token,
            refreshToken: response.refresh_token ?? old.refreshToken,
            expiresAt: now().addingTimeInterval(response.expires_in ?? 3600)
        )
        try saveTokens(renewed)
        return renewed.accessToken
    }

    private func revoke(refreshToken: String, clientID: String) async -> Bool {
        var delays = retryDelays[...]
        while true {
            let response = try? await postForm(
                Self.revokeURL,
                [("token", refreshToken), ("token_type_hint", "refresh_token"), ("client_id", clientID)])
            if response?.1.statusCode == 200 { return true }
            if let status = response?.1.statusCode, status < 500 { return false }
            guard !delays.isEmpty, (try? await Task.sleep(for: delays.removeFirst())) != nil else { return false }
        }
    }

    // MARK: - Storage

    private func loadRegistration() throws -> Registration? {
        try secretStore.loadSecret(account: Self.registrationSecretAccount)
            .flatMap { try? JSONDecoder().decode(Registration.self, from: Data($0.utf8)) }
    }

    private func loadTokens() throws -> Tokens? {
        if let tokens { return tokens }
        tokens = try secretStore.loadSecret(account: Self.tokensSecretAccount)
            .flatMap { try? JSONDecoder().decode(Tokens.self, from: Data($0.utf8)) }
        return tokens
    }

    private func saveTokens(_ new: Tokens) throws {
        // The old refresh token is already void, so keep the new one even if the keychain refuses it.
        tokens = new
        try save(new, account: Self.tokensSecretAccount)
    }

    private func deleteTokens() throws {
        tokens = nil
        try secretStore.deleteSecret(account: Self.tokensSecretAccount)
    }

    private func save(_ value: some Encodable, account: String) throws {
        try secretStore.saveSecret(String(decoding: try JSONEncoder().encode(value), as: UTF8.self), account: account)
    }

    // MARK: - HTTP

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ChatGPTError.interrupted }
        return (data, http)
    }

    private func postForm(_ url: URL, _ fields: [(String, String)]) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(Self.formEncoded(fields).utf8)
        return try await send(request)
    }

    static func authorizationURL(
        registration: Registration, redirectURI: String, state: String, nonce: String, verifier: String
    ) -> URL {
        var fields = [
            ("client_id", registration.clientID ?? firstSignInClientID),
            ("ext_agent_host_id", registration.hostID),
            ("response_type", "code"),
            ("redirect_uri", redirectURI),
            ("scope", scopes),
            ("resource", apiBaseURL),
            ("state", state),
            ("nonce", nonce),
            ("code_challenge_method", "S256"),
            ("code_challenge", Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded),
        ]
        if registration.clientID == nil {
            fields.append(("agent_name_hint", appName))
        } else if let email = registration.email {
            fields.append(("login_hint", email))
        }
        if registration.needsConsent {
            fields.append(("prompt", "consent"))
        }
        return URL(string: "\(authorizeURL)?\(formEncoded(fields))")!
    }

    private static func formEncoded(_ fields: [(String, String)]) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return fields.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&")
    }

    private static func randomToken() -> String {
        Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }).base64URLEncoded
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw LLMClientError.decodingError(error.localizedDescription)
        }
    }

    // MARK: - Responses

    /// Errors come as `{"error": {"code", "message"}}`, `{"error": "code"}` or `{"detail": "..."}`.
    private static func errorDetail(in object: [String: Any]) -> (code: String?, text: String?) {
        if let error = object["error"] as? [String: Any] {
            return (error["code"] as? String, error["message"] as? String ?? error["code"] as? String)
        }
        let code = object["error"] as? String
        return (code, object["error_description"] as? String ?? object["detail"] as? String ?? code)
    }

    private static func errorDetail(in body: Data) -> (code: String?, text: String?) {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return (nil, nil) }
        return errorDetail(in: object)
    }

    private static func error(status: Int, body: Data) -> ChatGPTError {
        let detail = errorDetail(in: body)
        return error(code: detail.code, status: status, message: detail.text ?? String(decoding: body, as: UTF8.self))
    }

    private static func error(code: String?, status: Int, message: String) -> ChatGPTError {
        switch code {
        case "subscription_sharing_usage_limit_exceeded": return .usageLimitReached
        case "subscription_sharing_user_not_eligible": return .notEligible
        case "chatpass_v2_scope_not_authorized", "chatpass_v2_invalid_authorization_context": return .planUseNotAllowed
        case "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable": return .unavailable
        default: break
        }
        switch status {
        case 401: return .notSignedIn
        case 503: return .unavailable
        default: return .requestFailed(status: status, message: message)
        }
    }

    /// Joins the answer from a complete stream of server-sent events. Nothing counts before `response.completed`.
    static func text(fromEventStream stream: Data) throws -> String {
        var messages: [String] = []
        var deltas = ""
        for line in String(decoding: stream, as: UTF8.self).split(whereSeparator: \.isNewline) where line.hasPrefix("data:") {
            guard let event = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8)) as? [String: Any] else {
                continue
            }
            switch event["type"] as? String {
            case "response.output_text.delta":
                deltas += event["delta"] as? String ?? ""
            case "response.output_item.done":
                // Besides the answer, models may send short remarks on what they are doing.
                guard let item = event["item"] as? [String: Any], item["type"] as? String == "message",
                    item["phase"] as? String != "commentary", let parts = item["content"] as? [[String: Any]]
                else { continue }
                messages.append(
                    parts.filter { $0["type"] as? String == "output_text" }.compactMap { $0["text"] as? String }.joined())
            case "response.completed":
                return messages.isEmpty ? deltas : messages.joined(separator: "\n")
            case "response.failed":
                let detail = errorDetail(in: event["response"] as? [String: Any] ?? [:])
                throw error(code: detail.code, status: 200, message: detail.text ?? "")
            case "error":
                let detail = errorDetail(in: event)
                throw error(
                    code: detail.code ?? event["code"] as? String, status: 200,
                    message: detail.text ?? event["message"] as? String ?? "")
            case "response.incomplete":
                throw ChatGPTError.interrupted
            default:
                continue
            }
        }
        throw ChatGPTError.interrupted
    }
}
