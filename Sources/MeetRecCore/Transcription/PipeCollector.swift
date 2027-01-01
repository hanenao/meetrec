import Foundation
import os

/// Collects what a subprocess writes to a pipe.
///
/// All reading happens in the handle's readability handler. Reading the rest from the termination handler instead
/// would race with a handler call that has taken a chunk from the pipe but not stored it yet, and lose that chunk.
final class PipeCollector: Sendable {
    private let data = OSAllocatedUnfairLock(initialState: Data())
    /// Not a `DispatchGroup`: that one traps if it is released before the end, as when the process fails to launch.
    private let ended = DispatchSemaphore(value: 0)

    init(_ pipe: Pipe, onChunk: (@Sendable (Data) -> Void)? = nil) {
        pipe.fileHandleForReading.readabilityHandler = { [data, ended] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                handle.readabilityHandler = nil
                ended.signal()
                return
            }
            data.withLock { $0.append(chunk) }
            onChunk?(chunk)
        }
    }

    /// Blocks until every writer has closed the pipe, then returns everything that was written.
    func waitUntilEnd() -> Data {
        ended.wait()
        ended.signal()
        return data.withLock { $0 }
    }
}
