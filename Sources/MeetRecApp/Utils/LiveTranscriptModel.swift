import Foundation
import MeetRecCore

/// UI state of the provisional transcript. Kept apart from `AppState` so that new lines only redraw the views showing them.
@MainActor
public final class LiveTranscriptModel: ObservableObject {
    @Published public private(set) var meetingID: UUID?
    @Published public private(set) var lines: [LiveTranscriptLine] = []
    @Published public private(set) var isRunning = false
    @Published public private(set) var failureMessage: String?

    private var session: LiveTranscriptionSession?

    public init() {}

    /// Begins transcribing `recorder`'s samples. A failure only affects the live transcript, never the recording.
    func start(meetingID: UUID, settings: AppSettings, modelManager: ModelManager, recorder: DualTrackRecorder) {
        reset()
        self.meetingID = meetingID
        do {
            let session = try LiveTranscriptionSession(
                settings: settings,
                modelManager: modelManager,
                onLine: { [weak self] line in
                    Task { @MainActor in self?.append(line, for: meetingID) }
                },
                onFailure: { [weak self] error in
                    Task { @MainActor in self?.fail(error, for: meetingID) }
                }
            )
            self.session = session
            isRunning = true
            recorder.setSampleTap { track, samples in
                session.feed(track: track, samples: samples)
            }
        } catch {
            failureMessage = error.localizedDescription
        }
    }

    /// Ends live transcription and frees its models. The lines stay visible until the final transcript is ready.
    public func stop() {
        session?.stop()
        session = nil
        isRunning = false
    }

    func reset() {
        stop()
        meetingID = nil
        lines = []
        failureMessage = nil
    }

    private func append(_ line: LiveTranscriptLine, for id: UUID) {
        guard id == meetingID else { return }
        // The two tracks finish utterances independently, so keep the list ordered by time.
        let index = lines.lastIndex { $0.startTime <= line.startTime }.map { $0 + 1 } ?? 0
        lines.insert(line, at: index)
    }

    private func fail(_ error: LiveTranscriptionError, for id: UUID) {
        guard id == meetingID, isRunning else { return }
        failureMessage = error.localizedDescription
        stop()
    }
}
