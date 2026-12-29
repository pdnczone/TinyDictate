import AVFoundation
import CoreAudio
import AudioToolbox

extension AudioInputDevice {
    static func listAvailableDevices() -> [Self] { [.systemDefault] + inputs().map(\.1) }

    fileprivate static func inputs() -> [(AudioDeviceID, Self)] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        func address(_ selector: AudioObjectPropertySelector, input: Bool = false) -> AudioObjectPropertyAddress {
            .init(mSelector: selector, mScope: input ? kAudioDevicePropertyScopeInput : kAudioObjectPropertyScopeGlobal,
                  mElement: kAudioObjectPropertyElementMain)
        }
        func string(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
            var key = address(selector)
            var value: Unmanaged<CFString>?
            var size = UInt32(MemoryLayout.size(ofValue: value))
            guard AudioObjectGetPropertyData(device, &key, 0, nil, &size, &value) == noErr,
                  let value else { return nil }
            return value.takeRetainedValue() as String
        }
        var key = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &key, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.stride)
        guard AudioObjectGetPropertyData(system, &key, 0, nil, &size, &ids) == noErr else { return [] }
        var defaultID = AudioDeviceID(0)
        key = address(kAudioHardwarePropertyDefaultInputDevice)
        size = UInt32(MemoryLayout<AudioDeviceID>.size)
        _ = AudioObjectGetPropertyData(system, &key, 0, nil, &size, &defaultID)
        return ids.compactMap { device in
            var config = address(kAudioDevicePropertyStreamConfiguration, input: true)
            var bytes: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(device, &config, 0, nil, &bytes) == noErr,
                  bytes >= MemoryLayout<AudioBufferList>.size else { return nil }
            let storage = UnsafeMutableRawPointer.allocate(byteCount: Int(bytes), alignment: MemoryLayout<AudioBufferList>.alignment)
            defer { storage.deallocate() }
            guard AudioObjectGetPropertyData(device, &config, 0, nil, &bytes, storage) == noErr else { return nil }
            let buffers = UnsafeMutableAudioBufferListPointer(storage.assumingMemoryBound(to: AudioBufferList.self))
            guard buffers.contains(where: { $0.mNumberChannels > 0 }),
                  let uid = string(device, kAudioDevicePropertyDeviceUID),
                  let name = string(device, kAudioObjectPropertyName) else { return nil }
            return (device, Self(uid: uid, name: name, isDefault: device == defaultID))
        }
    }
}

// One capture per tap. A stopped tap cannot deliver samples into a subsequent recording.
private final class Capture: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let lock = NSLock()
    private let test: Bool
    private let onChunk: (@Sendable ([Float]) -> Void)?
    private var active = true
    private var samples = [Float]()
    private var level: Float = 0
    private var bands = [Float](repeating: 0, count: 12)
    private var rawBands = [Float](repeating: 0, count: 12)

    init(_ converter: AVAudioConverter, test: Bool, onChunk: (@Sendable ([Float]) -> Void)?) {
        self.converter = converter
        self.test = test
        self.onChunk = onChunk
    }

    var tap: AVAudioNodeTapBlock { { [self] buffer, _ in receive(buffer) } }

    func receive(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard active, buffer.frameLength > 0 else { return }
        let frames = ceil(Double(buffer.frameLength) * 16000 / buffer.format.sampleRate) + 32
        guard frames.isFinite, frames > 0, frames < Double(UInt32.max),
              let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: UInt32(frames)) else { return }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, flag in
            if supplied { flag.pointee = .noDataNow; return nil }
            supplied = true
            flag.pointee = .haveData
            return buffer
        }
        guard status != .error, let data = output.floatChannelData?[0], output.frameLength > 0 else { return }
        let chunk = UnsafeBufferPointer(start: data, count: Int(output.frameLength)).map {
            $0.isFinite ? max(-1, min(1, $0)) : 0
        }
        var rawLevel: Float = 0
        td_audio_analyze_bands(chunk, chunk.count, &rawLevel, &rawBands)
        level = smooth(level, rawLevel)
        guard !test else { return }
        for index in bands.indices {
            bands[index] = smooth(bands[index], rawBands[index])
        }
        samples.append(contentsOf: chunk)
        onChunk?(chunk)
    }

    private func smooth(_ old: Float, _ new: Float) -> Float {
        old + (new - old) * (new > old ? 0.68 : 0.22)
    }

    func meter() -> (Float, [Float]) {
        lock.lock()
        defer { lock.unlock() }
        return (level, bands)
    }
    func finish() -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        active = false
        return samples
    }
}

@MainActor final class AudioRecorder {
    private var engine: AVAudioEngine?
    private var capture: Capture?
    var onChunk: (@Sendable ([Float]) -> Void)?
    var level: Float { capture?.meter().0 ?? 0 }
    var bands: [Float] { capture?.meter().1 ?? Array(repeating: 0, count: 12) }

    func startMicTest(selectedMicUID: String) throws { try start(selectedMicUID: selectedMicUID, test: true) }
    func stopMicTest() { _ = stop() }

    func start(selectedMicUID: String, test: Bool = false) throws {
        _ = stop()
        var audio = AVAudioEngine()
        if selectedMicUID != AudioInputDevice.systemDefault.uid,
           var device = AudioInputDevice.inputs().first(where: { $0.1.uid == selectedMicUID })?.0 {
            func select(_ unit: AudioUnit?) -> OSStatus {
                guard let unit else { return -1 }
                return AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global,
                                              0, &device, UInt32(MemoryLayout<AudioDeviceID>.size))
            }
            let status: OSStatus
            #if compiler(>=6.4)
            if #available(macOS 27, *) {
                status = audio.inputNode.withAudioUnit { select($0) }
            } else {
                status = select(audio.inputNode.audioUnit)
            }
            #else
            status = select(audio.inputNode.audioUnit)
            #endif
            if status != noErr { audio = AVAudioEngine() }
        }
        let node = audio.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0,
              let mono = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1),
              let converter = AVAudioConverter(from: format, to: mono) else {
            throw DictationFailure("No usable microphone input.")
        }
        let current = Capture(converter, test: test, onChunk: onChunk)
        let tap = current.tap
        #if compiler(>=6.4)
        if #available(macOS 27, *) {
            try node.__installTap(onBus: 0, bufferSize: 1024, format: format, error: (), block: tap)
        } else {
            node.installTap(onBus: 0, bufferSize: 1024, format: format, block: tap)
        }
        #else
        node.installTap(onBus: 0, bufferSize: 1024, format: format, block: tap)
        #endif
        do {
            try audio.start()
            engine = audio
            capture = current
        } catch {
            node.removeTap(onBus: 0)
            throw error
        }
    }

    @discardableResult func stop() -> [Float] {
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
        let result = capture?.finish() ?? []
        capture = nil
        return result
    }
}
