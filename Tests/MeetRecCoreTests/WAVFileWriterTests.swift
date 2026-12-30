import Foundation
import MeetRecCore
import Testing

@Suite("WAVFileWriter Tests")
struct WAVFileWriterTests {
    @Test("Writes valid 16kHz 16-bit PCM mono WAV header and payload")
    func writesValidWAV() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetrec-wav-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("test.wav")
        let writer = try WAVFileWriter(url: url, sampleRate: 16_000)

        let samples: [Float] = [0.0, 0.5, -0.5, 1.0, -1.0]
        try writer.append(samples: samples)
        try writer.appendSilence(frameCount: 155)
        #expect(writer.totalFramesWritten == 160)
        try writer.close()

        let data = try Data(contentsOf: url)
        #expect(data.count == 44 + 160 * 2)
        #expect(String(data: data[0..<4], encoding: .ascii) == "RIFF")
        #expect(String(data: data[8..<12], encoding: .ascii) == "WAVE")
        #expect(String(data: data[12..<16], encoding: .ascii) == "fmt ")
        #expect(String(data: data[36..<40], encoding: .ascii) == "data")

        let dataSize = data.subdata(in: 40..<44).withUnsafeBytes { $0.load(as: UInt32.self).littleEndian }
        #expect(dataSize == 320)
    }

    @Test("AudioLevelMeter normalizes silence and active RMS")
    func audioLevelMeterBehavior() {
        let meter = AudioLevelMeter(historyCount: 12)
        let loud = Array(repeating: Float(0.5), count: 256)
        loud.withUnsafeBufferPointer { ptr in
            meter.update(track: .microphone, samples: ptr)
        }
        let snap = meter.snapshot()
        #expect(snap.micLevel > 0.7)
        #expect(snap.systemLevel == 0)
        #expect(snap.micWaveform.count == 12)
    }
}
