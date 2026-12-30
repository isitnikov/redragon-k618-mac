import Foundation
import IOKit.hid
import CryptoKit

enum LightingError: Error {
    case permission
    case failure(String)
}

enum Keyboard {
    static let header: [UInt8] = [6,8,0,0,1,0,122,1]
    static let identity: [UInt8] = [6,130,1,0,1,0,6,0]
    static let config: [UInt8] = [6,132,0,0,1,0,128,0]

    static func check(_ code: IOReturn) throws {
        guard code != 0 else { return }
        if code == kIOReturnNotPermitted { throw LightingError.permission }
        throw LightingError.failure(String(format: "USB HID error 0x%08x. Reconnect the keyboard.", code))
    }

    static func validate(_ reply: [UInt8], request: [UInt8]) throws -> [UInt8] {
        let length = request == identity ? 14 : 136
        guard [length,520].contains(reply.count), reply.starts(with: request),
              reply.dropFirst(length).allSatisfy({ $0 == 0 }),
              length == 14 ? Array(reply[8..<14]) == [3,0,0,0,0,106] : Array(reply[134..<136]) == [90,165]
        else { throw LightingError.failure("Unexpected K618 response. Lighting stopped.") }
        return Array(reply.prefix(length))
    }

    static func run(_ preset: Preset) async throws {
        try stream(preset, audio: preset.isEqualizer ? AudioSource.shared : nil)
    }

    static func loadFrame(_ preset: Preset) throws -> [UInt8] {
        if !preset.builtIn { return try preset.packet() }
        guard let url = Bundle.main.url(forResource: preset.argument, withExtension: "rgb"),
              let data = try? Data(contentsOf: url), data.count == 520, data.starts(with: header)
        else { throw LightingError.failure("Invalid preset file.") }
        return Array(data)
    }

    private static func stream(_ preset: Preset, audio: AudioSource?) throws {
        guard !Task.isCancelled else { return }
        let frame = audio == nil ? try loadFrame(preset) : []
        let manager = IOHIDManagerCreate(nil, 0)
        defer { IOHIDManagerClose(manager, 0) }
        IOHIDManagerSetDeviceMatching(manager, ["VendorID": 0x258a, "ProductID": 0x010c] as CFDictionary)
        let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
        let matches = devices.filter { device in
            func get(_ name: String) -> Any? { IOHIDDeviceGetProperty(device, name as CFString) }
            guard get("Transport") as? String == "USB", get("MaxFeatureReportSize") as? Int == 520,
                  let desc = get("ReportDescriptor") as? Data else { return false }
            return SHA256.hash(data: desc).map { String(format: "%02x", $0) }.joined() ==
                "3244325f728b9a59a78b6aa12eadd4d9069f3e15e7dd817ea2de3a10fb8c6c6f"
        }
        guard matches.count == 1, let dev = matches.first else {
            throw LightingError.failure("Connect one K618 PRO via USB and select a preset.")
        }
        try check(IOHIDDeviceOpen(dev, 0))
        defer { IOHIDDeviceClose(dev, 0) }
        func send(_ packet: [UInt8]) throws {
            try check(IOHIDDeviceSetReport(dev, kIOHIDReportTypeFeature, 6, packet, packet.count))
        }
        func query(_ request: [UInt8]) throws -> [UInt8] {
            try send(request + Array(repeating: 0, count: 512))
            Thread.sleep(forTimeInterval: 0.05)
            var reply = [UInt8](repeating: 0, count: 520)
            reply[0] = 6
            var count = 520
            try check(IOHIDDeviceGetReport(dev, kIOHIDReportTypeFeature, 6, &reply, &count))
            return try validate(Array(reply.prefix(count)), request: request)
        }
        _ = try query(identity)
        let before = try query(config)
        guard !Task.isCancelled else { return }
        if let audio {
            try audio.acquire()
            defer { audio.release() }
            while !Task.isCancelled {
                try send(Spectrum.frame(audio.levels(), preset: preset))
                Thread.sleep(forTimeInterval: 0.04)
            }
        } else {
            while !Task.isCancelled {
                try send(frame)
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
        Thread.sleep(forTimeInterval: 0.6)
        guard try query(config) == before else {
            throw LightingError.failure("Keyboard settings changed. Check the keyboard.")
        }
    }
}
