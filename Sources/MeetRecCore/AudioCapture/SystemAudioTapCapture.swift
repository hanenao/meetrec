import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import os

public enum SystemAudioTapError: Error, LocalizedError {
    case processTapCreationFailed(OSStatus)
    case tapFormatUnavailable(OSStatus)
    case aggregateDeviceCreationFailed(OSStatus)
    case ioProcCreationFailed(OSStatus)
    case deviceStartFailed(OSStatus)
    case unsupportedAudioFormat

    public var errorDescription: String? {
        switch self {
        case .processTapCreationFailed(let status):
            return "Core Audio Process Tap の作成に失敗しました (OSStatus: \(status))。システム音声録音の権限を確認してください。"
        case .tapFormatUnavailable(let status):
            return "Process Tap のオーディオフォーマット取得に失敗しました (OSStatus: \(status))。"
        case .aggregateDeviceCreationFailed(let status):
            return "集計オーディオデバイスの作成に失敗しました (OSStatus: \(status))。"
        case .ioProcCreationFailed(let status):
            return "オーディオ IOProc の登録に失敗しました (OSStatus: \(status))。"
        case .deviceStartFailed(let status):
            return "システム音声キャプチャの開始に失敗しました (OSStatus: \(status))。"
        case .unsupportedAudioFormat:
            return "システム音声のフォーマット変換を初期化できませんでした。"
        }
    }
}

/// Captures system audio without virtual drivers using macOS 14.2+ Core Audio Process Tap.
@available(macOS 14.2, *)
public final class SystemAudioTapCapture: @unchecked Sendable {
    public typealias SamplesHandler = @Sendable (UnsafeBufferPointer<Float>, TimeInterval) -> Void

    private let targetFormat: AVAudioFormat
    private let ioQueue = DispatchQueue(label: "com.hanenao.meetrec.system-tap", qos: .userInitiated)
    private let lock = OSAllocatedUnfairLock()

    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateDeviceID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?
    private var isRunning = false

    public init(targetSampleRate: Double = 16_000) {
        self.targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetSampleRate,
            channels: 1,
            interleaved: false
        )!
    }

    deinit {
        stop()
    }

    public func start(
        referenceStartUptime: TimeInterval,
        onSamples: @escaping SamplesHandler
    ) throws {
        try lock.withLock {
            guard !isRunning else { return }

            do {
                let excludedObjects = Self.currentProcessAudioObjectID().map { [$0] } ?? []
                let tapDescription = CATapDescription(stereoGlobalTapButExcludeProcesses: excludedObjects)
                tapDescription.uuid = UUID()
                tapDescription.name = "MeetRec System Audio Tap"
                tapDescription.muteBehavior = .unmuted
                tapDescription.isPrivate = true

                var createdTapID: AudioObjectID = kAudioObjectUnknown
                let tapStatus = AudioHardwareCreateProcessTap(tapDescription, &createdTapID)
                guard tapStatus == noErr, createdTapID != kAudioObjectUnknown else {
                    throw SystemAudioTapError.processTapCreationFailed(tapStatus)
                }
                self.tapID = createdTapID

                var streamDesc = AudioStreamBasicDescription()
                var propSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
                var formatAddress = AudioObjectPropertyAddress(
                    mSelector: kAudioTapPropertyFormat,
                    mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain
                )
                let fmtStatus = AudioObjectGetPropertyData(
                    createdTapID,
                    &formatAddress,
                    0,
                    nil,
                    &propSize,
                    &streamDesc
                )
                guard fmtStatus == noErr else {
                    throw SystemAudioTapError.tapFormatUnavailable(fmtStatus)
                }

                guard let sourceFormat = AVAudioFormat(streamDescription: &streamDesc),
                    let converter = AVAudioConverter(from: sourceFormat, to: targetFormat)
                else {
                    throw SystemAudioTapError.unsupportedAudioFormat
                }

                let aggregateUID = "com.hanenao.meetrec.tap.\(UUID().uuidString)"
                let subTapConfig: [String: Any] = [
                    kAudioSubTapUIDKey as String: tapDescription.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey as String: true,
                ]
                let aggregateConfig: [String: Any] = [
                    kAudioAggregateDeviceNameKey as String: "MeetRec System Audio Aggregate",
                    kAudioAggregateDeviceUIDKey as String: aggregateUID,
                    kAudioAggregateDeviceIsPrivateKey as String: true,
                    kAudioAggregateDeviceIsStackedKey as String: false,
                    kAudioAggregateDeviceTapAutoStartKey as String: true,
                    kAudioAggregateDeviceTapListKey as String: [subTapConfig],
                ]

                var createdAggID: AudioObjectID = kAudioObjectUnknown
                let aggStatus = AudioHardwareCreateAggregateDevice(aggregateConfig as CFDictionary, &createdAggID)
                guard aggStatus == noErr, createdAggID != kAudioObjectUnknown else {
                    throw SystemAudioTapError.aggregateDeviceCreationFailed(aggStatus)
                }
                self.aggregateDeviceID = createdAggID

                let targetFormat = self.targetFormat
                let srcDesc = streamDesc
                let bytesPerFrame = max(1, Int(srcDesc.mBytesPerFrame))
                let isInterleaved = (srcDesc.mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0

                var createdIOProcID: AudioDeviceIOProcID?
                let procStatus = AudioDeviceCreateIOProcIDWithBlock(
                    &createdIOProcID,
                    createdAggID,
                    ioQueue
                ) { _, inInputData, _, _, _ in
                    let bufferList = UnsafeMutableAudioBufferListPointer(
                        UnsafeMutablePointer(mutating: inInputData)
                    )
                    guard let firstBuf = bufferList.first, firstBuf.mDataByteSize > 0 else { return }

                    let frameCount: AVAudioFrameCount
                    if isInterleaved {
                        frameCount = AVAudioFrameCount(Int(firstBuf.mDataByteSize) / bytesPerFrame)
                    } else {
                        frameCount = AVAudioFrameCount(Int(firstBuf.mDataByteSize) / MemoryLayout<Float>.size)
                    }
                    guard frameCount > 0 else { return }

                    guard let inputPCM = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: frameCount) else {
                        return
                    }
                    inputPCM.frameLength = frameCount

                    let dstBuffers = UnsafeMutableAudioBufferListPointer(inputPCM.mutableAudioBufferList)
                    let copyCount = min(bufferList.count, dstBuffers.count)
                    for i in 0..<copyCount {
                        guard let src = bufferList[i].mData, let dst = dstBuffers[i].mData else { continue }
                        let byteCount = min(Int(bufferList[i].mDataByteSize), Int(dstBuffers[i].mDataByteSize))
                        memcpy(dst, src, byteCount)
                        dstBuffers[i].mDataByteSize = UInt32(byteCount)
                    }

                    let ratio = targetFormat.sampleRate / sourceFormat.sampleRate
                    let outCapacity = AVAudioFrameCount(Double(frameCount) * ratio) + 64
                    guard
                        let outPCM = AVAudioPCMBuffer(
                            pcmFormat: targetFormat,
                            frameCapacity: max(64, outCapacity)
                        )
                    else { return }

                    var convError: NSError?
                    var fed = false
                    let status = converter.convert(to: outPCM, error: &convError) { _, outStatus in
                        if fed {
                            outStatus.pointee = .noDataNow
                            return nil
                        }
                        fed = true
                        outStatus.pointee = .haveData
                        return inputPCM
                    }

                    guard status != .error, convError == nil,
                        outPCM.frameLength > 0,
                        let samples = outPCM.floatChannelData?[0]
                    else {
                        return
                    }

                    let elapsed = max(0, ProcessInfo.processInfo.systemUptime - referenceStartUptime)
                    onSamples(UnsafeBufferPointer(start: samples, count: Int(outPCM.frameLength)), elapsed)
                }

                guard procStatus == noErr, let createdIOProcID else {
                    throw SystemAudioTapError.ioProcCreationFailed(procStatus)
                }
                self.ioProcID = createdIOProcID

                let startStatus = AudioDeviceStart(createdAggID, createdIOProcID)
                guard startStatus == noErr else {
                    throw SystemAudioTapError.deviceStartFailed(startStatus)
                }

                self.isRunning = true
            } catch {
                teardownLocked()
                throw error
            }
        }
    }

    public func stop() {
        let resources: (AudioDeviceIOProcID?, AudioObjectID, AudioObjectID) = lock.withLock {
            let captured = (ioProcID, aggregateDeviceID, tapID)
            self.ioProcID = nil
            self.aggregateDeviceID = kAudioObjectUnknown
            self.tapID = kAudioObjectUnknown
            self.isRunning = false
            return captured
        }
        Self.teardown(ioProcID: resources.0, aggregateDeviceID: resources.1, tapID: resources.2)
    }

    private func teardownLocked() {
        let captured = (ioProcID, aggregateDeviceID, tapID)
        self.ioProcID = nil
        self.aggregateDeviceID = kAudioObjectUnknown
        self.tapID = kAudioObjectUnknown
        self.isRunning = false
        Self.teardown(ioProcID: captured.0, aggregateDeviceID: captured.1, tapID: captured.2)
    }

    private static func teardown(
        ioProcID: AudioDeviceIOProcID?,
        aggregateDeviceID: AudioObjectID,
        tapID: AudioObjectID
    ) {
        if let ioProcID, aggregateDeviceID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateDeviceID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateDeviceID, ioProcID)
        }
        if aggregateDeviceID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
        }
    }

    private static func currentProcessAudioObjectID() -> AudioObjectID? {
        var pid = ProcessInfo.processInfo.processIdentifier
        var objectID: AudioObjectID = kAudioObjectUnknown
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            UInt32(MemoryLayout<pid_t>.size),
            &pid,
            &size,
            &objectID
        )
        guard status == noErr, objectID != kAudioObjectUnknown else {
            return nil
        }
        return objectID
    }
}
