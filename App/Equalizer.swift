import Foundation
import CoreAudio
import Accelerate

struct Spectrum {
    static let size = 2048
    private let fft = try! vDSP.DiscreteFourierTransform<Float>(
        count: size, direction: .forward, transformType: .complexComplex, ofType: Float.self)
    private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized,
                                     count: size, isHalfWindow: false)
    private var levels = [Float](repeating: 0, count: 21)
    // 48 kHz, logarithmically spaced bands from bass to treble.
    private let edges = [1,3,4,5,7,9,12,16,21,28,37,49,65,86,114,151,200,265,351,465,616,820]

    mutating func analyze(_ samples: [Float]) -> [Float] {
        let bins = fft.transform(real: vDSP.multiply(samples, window),
                                 imaginary: [Float](repeating: 0, count: Self.size))
        for x in levels.indices {
            var power: Float = 0
            for i in edges[x]..<edges[x+1] {
                power += bins.real[i]*bins.real[i] + bins.imaginary[i]*bins.imaginary[i]
            }
            let db = 10 * log10f(max(power, 1e-10) / 262144)
            let target = min(1, max(0, (db + 58 + Float(x)*0.6) / 50))
            levels[x] = max(target, levels[x] - 0.085)
        }
        return levels
    }

    static func frame(_ levels: [Float], preset: Preset = .equalizer) -> [UInt8] {
        let direction = preset.direction ?? .up
        let bands = preset.bands ?? Preset.defaultBands
        let background = preset.background ?? 0
        let vertical = direction == .up || direction == .down
        let length = vertical ? 6 : 21
        // Combine contiguous frequency bins into one bar per physical row.
        let bars: [Float] = vertical ? levels : (0..<6).map { row in
            let lo = row * 21 / 6
            let hi = (row + 1) * 21 / 6
            return levels[lo..<hi].max() ?? 0
        }
        var packet = Keyboard.header + [UInt8](repeating: 0, count: 512)
        for key in Keycap.keys {
            let distance: Int
            switch direction {
            case .up: distance = 5 - key.row
            case .down: distance = key.row
            case .right: distance = key.column
            case .left: distance = 20 - key.column
            }
            let level = bars[vertical ? key.column : key.row]
            let gain = min(1, max(0, level * Float(length) - Float(distance)))
            let rgb = bands[distance * 3 / length]
            for c in 0..<3 {
                let shift = 16 - c*8
                let foreground = Float((rgb >> shift) & 255)
                let base = Float((background >> shift) & 255)
                packet[8+key.id*3+c] = UInt8((base + (foreground-base)*gain).rounded())
            }
        }
        return packet
    }
}

// USB and the editor share one tap and the same spectrum, even with different palettes.
final class AudioSource: @unchecked Sendable {
    static let shared = AudioSource()
    private let lock = NSLock()
    private var capture: Equalizer?
    private var clients = 0
    private var last = -1.0
    private var cached = [Float](repeating: 0, count: 21)

    func acquire() throws {
        lock.lock()
        defer { lock.unlock() }
        if capture == nil {
            let audio = Equalizer()
            do { try audio.start() }
            catch { audio.stop(); throw error }
            capture = audio
            last = -1
        }
        clients += 1
    }

    func release() {
        lock.lock()
        defer { lock.unlock() }
        clients -= 1
        if clients == 0 {
            capture?.stop()
            capture = nil
        }
    }

    func levels() -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        if let capture, now-last >= 0.035 {
            cached = capture.readLevels()
            last = now
        }
        return cached
    }
}

final class Equalizer {
    private let queue = DispatchQueue(label: "local.horus.audio")
    private var tap: AudioObjectID = 0
    private var device: AudioObjectID = 0
    private var callback: AudioDeviceIOProcID?
    private var spectrum = Spectrum()
    private var samples = [Float](repeating: 0, count: Spectrum.size)
    private var updated = false

    private func check(_ status: OSStatus, _ step: String) throws {
        guard status != noErr else { return }
        throw LightingError.failure("System audio unavailable (\(step), \(status)). Check System Audio Recording access for Horus in Privacy & Security.")
    }

    func start() throws {
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: [])
        description.name = "Horus Equalizer"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try check(AudioHardwareCreateProcessTap(description, &tap), "create tap")
        let properties: [String: Any] = [
            kAudioAggregateDeviceNameKey: description.name,
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString]]
        ]
        try check(AudioHardwareCreateAggregateDevice(properties as CFDictionary, &device), "create audio input")
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: format))
        try check(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format), "read format")
        guard format.mChannelsPerFrame == 1, format.mBitsPerChannel == 32,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0 else {
            throw LightingError.failure("Unsupported system audio format.")
        }
        let status = AudioDeviceCreateIOProcIDWithBlock(&callback, device, queue) {
            [weak self] _, input, _, _, _ in
            guard let self, input.pointee.mNumberBuffers > 0 else { return }
            let buffer = input.pointee.mBuffers
            guard let raw = buffer.mData, buffer.mNumberChannels == 1 else { return }
            let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.stride
            self.append(UnsafeBufferPointer(start: raw.assumingMemoryBound(to: Float.self), count: count))
        }
        try check(status, "register audio callback")
        try check(AudioDeviceStart(device, callback), "start audio")
    }

    func stop() {
        if let callback {
            AudioDeviceStop(device, callback)
            AudioDeviceDestroyIOProcID(device, callback)
            self.callback = nil
        }
        if device != 0 { AudioHardwareDestroyAggregateDevice(device); device = 0 }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap); tap = 0 }
    }

    func append(_ input: UnsafeBufferPointer<Float>) {
        let n = min(input.count, Spectrum.size)
        guard n > 0 else { return }
        samples.withUnsafeMutableBufferPointer { buf in
            let keep = Spectrum.size - n
            memmove(buf.baseAddress!, buf.baseAddress! + n, keep * 4)
            (buf.baseAddress! + keep).update(from: input.baseAddress! + input.count - n, count: n)
        }
        updated = true
    }

    func readLevels() -> [Float] {
        var snapshot = [Float](repeating: 0, count: Spectrum.size)
        queue.sync {
            if updated {
                _ = snapshot.withUnsafeMutableBufferPointer { $0.update(from: samples) }
                updated = false
            }
        }
        return spectrum.analyze(snapshot)
    }
}
