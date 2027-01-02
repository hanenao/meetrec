import Foundation
import Network
import os

/// Receives the single redirect that ends a browser sign-in. Reachable only from this Mac.
final class LoopbackCallbackServer: @unchecked Sendable {
    private struct Outcome {
        var continuation: CheckedContinuation<[String: String], any Error>?
        var result: Result<[String: String], any Error>?
    }

    private static let maxRequestBytes = 32 * 1024

    private let listener: NWListener
    private let queue = DispatchQueue(label: "com.hanenao.meetrec.signin")
    private let path: String
    private let expectedState: String
    private let outcome = OSAllocatedUnfairLock(initialState: Outcome())

    private init(path: String, expectedState: String) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        self.listener = try NWListener(using: parameters)
        self.path = path
        self.expectedState = expectedState
    }

    static func start(path: String, expectedState: String) async throws -> LoopbackCallbackServer {
        let server = try LoopbackCallbackServer(path: path, expectedState: expectedState)
        server.listener.newConnectionHandler = { [weak server] connection in
            guard let server else { return connection.cancel() }
            connection.start(queue: server.queue)
            server.receive(on: connection, buffered: Data())
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let pending = OSAllocatedUnfairLock(initialState: Optional(continuation))
            server.listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    pending.withLock { $0.take() }?.resume()
                case .failed(let error):
                    pending.withLock { $0.take() }?.resume(throwing: error)
                case .cancelled:
                    pending.withLock { $0.take() }?.resume(throwing: CancellationError())
                default:
                    break
                }
            }
            server.listener.start(queue: server.queue)
        }
        return server
    }

    var callbackURL: String { "http://127.0.0.1:\(listener.port?.rawValue ?? 0)\(path)" }

    func stop() {
        listener.cancel()
    }

    /// Returns the query of the first request that carries the expected `state`; anything else is turned away.
    func waitForCallback(timeout: Duration) async throws -> [String: String] {
        let timer = Task {
            try await Task.sleep(for: timeout)
            finish(.failure(ChatGPTError.signInTimedOut))
        }
        defer {
            timer.cancel()
            stop()
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let result = outcome.withLock { outcome -> Result<[String: String], any Error>? in
                    if outcome.result == nil { outcome.continuation = continuation }
                    return outcome.result
                }
                if let result { continuation.resume(with: result) }
            }
        } onCancel: {
            finish(.failure(CancellationError()))
        }
    }

    private func finish(_ result: Result<[String: String], any Error>) {
        let continuation = outcome.withLock { outcome -> CheckedContinuation<[String: String], any Error>? in
            guard outcome.result == nil else { return nil }
            outcome.result = result
            return outcome.continuation.take()
        }
        continuation?.resume(with: result)
    }

    private func receive(on connection: NWConnection, buffered: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8 * 1024) { [weak self] chunk, _, isComplete, error in
            guard let self else { return connection.cancel() }
            let request = buffered + (chunk ?? Data())
            if request.range(of: Data("\r\n\r\n".utf8)) != nil {
                self.respond(to: request, on: connection)
            } else if isComplete || error != nil || request.count > Self.maxRequestBytes {
                connection.cancel()
            } else {
                self.receive(on: connection, buffered: request)
            }
        }
    }

    private func respond(to request: Data, on connection: NWConnection) {
        let query = Self.query(ofRequest: request, path: path)
        let isExpected = query?["state"] == expectedState
        let body =
            isExpected
            ? "<h1>MeetRec に戻ってください</h1><p>このタブは閉じてかまいません。</p>"
            : "<h1>このページは使えません</h1>"
        let html = """
            <!doctype html><html lang="ja"><meta charset="utf-8"><title>MeetRec</title>\
            <style>body{font:16px -apple-system,sans-serif;margin:20vh auto;max-width:28em;text-align:center;\
            color-scheme:light dark}h1{font-size:22px}</style>\(body)</html>
            """
        let head = """
            HTTP/1.1 \(isExpected ? "200 OK" : "404 Not Found")\r
            Content-Type: text/html; charset=utf-8\r
            Content-Length: \(html.utf8.count)\r
            Cache-Control: no-store\r
            Referrer-Policy: no-referrer\r
            Connection: close\r
            \r

            """
        connection.send(
            content: Data((head + html).utf8), contentContext: .finalMessage, isComplete: true,
            completion: .contentProcessed { _ in connection.cancel() })
        if isExpected, let query {
            finish(.success(query))
        }
    }

    /// The query parameters of `GET <path>?...`, or `nil` for any other request.
    static func query(ofRequest request: Data, path: String) -> [String: String]? {
        let firstLine = String(decoding: request.prefix { $0 != UInt8(ascii: "\r") }, as: UTF8.self)
        let parts = firstLine.split(separator: " ")
        guard parts.count == 3, parts[0] == "GET",
            // Form encoding writes a space as "+", which `URLComponents` would leave as it is.
            let components = URLComponents(string: parts[1].replacingOccurrences(of: "+", with: "%20")),
            components.path == path
        else { return nil }
        return Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { first, _ in first }
    }
}
