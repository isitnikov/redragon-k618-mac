import AppKit
import ImageIO
import Foundation


@main struct KeyboardTests {
    static func main() throws {
        do {
            try Keyboard.check(Int32(bitPattern: 0xe00002e2))
            fatalError("Expected permission error")
        } catch LightingError.permission {}
        for (request, tail) in [(Keyboard.identity, [UInt8](arrayLiteral: 3,0,0,0,0,106)),
                                (Keyboard.config, Array(repeating: UInt8(0), count: 126) + [90,165])] {
            let reply = request + tail
            let validated = try Keyboard.validate(reply + Array(repeating: 0, count: 520 - reply.count), request: request)
            precondition(validated == reply)
            do {
                _ = try Keyboard.validate(Array(reply.dropLast()), request: request)
                fatalError("Accepted a truncated reply")
            } catch LightingError.failure {}
        }
        let keys = Keycap.keys
        precondition(keys.count == 104 && Set(keys.map(\.id)).count == 104)
        precondition(Preset.originals.allSatisfy(\.builtIn))
        let w = keys.first { $0.label == "W" }!
        precondition(w.id == 14)
        for (mode, count) in [(PaintMode.all,104),(.row,21),(.column,6),(.key,1)] {
            var custom = Preset(name: "Custom", icon: "star.fill", enabled: false, visible: false)
            custom.paint(0x123456, at: w, mode: mode)
            precondition(keys.filter { custom.colors[$0.id] == 0x123456 }.count == count)
            let data = try JSONEncoder().encode(custom)
            let restored = try JSONDecoder().decode(Preset.self, from: data)
            precondition(restored == custom && !restored.builtIn)
            let bytes = try Keyboard.loadFrame(restored)
            precondition(bytes.count == 520 && bytes.starts(with: Keyboard.header))
            precondition(Array(bytes[50..<53]) == [18,52,86])
            precondition(bytes[26..<29].allSatisfy { $0 == 0 })
        }
        let context = CGContext(data: nil, width: 160, height: 80, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 80, height: 80))
        let png = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
        let source = CGImageSourceCreateWithData(png as CFData, nil)!
        let thumbnail = Preset.thumbnail(source)!
        let bitmap = NSBitmapImageRep(data: thumbnail)!
        precondition(bitmap.pixelsWide == 48 && bitmap.pixelsHigh == 24 && bitmap.hasAlpha)
        let customIcon = Preset(name: "Image", icon: "custom", iconPNG: thumbnail)
        let encoded = try JSONEncoder().encode([customIcon])
        let loaded = Preset.restored(try JSONDecoder().decode([Preset].self, from: encoded)).last!
        precondition(loaded == customIcon && loaded.menuImage?.size == NSSize(width: 21, height: 10.5))
        precondition(Preset.standard.menuImage == nil)
        print("Preset and icon checks passed")
        var spectrum = Spectrum()
        let silence = [Float](repeating: 0, count: Spectrum.size)
        let dark = Spectrum.frame(spectrum.analyze(silence))
        precondition(dark.count == 520 && dark.starts(with: Keyboard.header))
        precondition(dark.dropFirst(8).allSatisfy { $0 == 0 })
        for (bin, column) in [(4,2), (43,10), (400,18)] {
            let tone = silence.indices.map { sinf(2 * Float.pi * Float(bin * $0) / Float(Spectrum.size)) }
            let levels = spectrum.analyze(tone)
            precondition(levels[column] > 0.95)
            let frame = Spectrum.frame(levels)
            let offset = 8 + (column * 6 + 1) * 3
            let rgb = Int(frame[offset])*65536 + Int(frame[offset+1])*256 + Int(frame[offset+2])
            precondition(rgb == Preset.defaultBands[2])
            for _ in 0..<15 { _ = spectrum.analyze(silence) }
            precondition(Spectrum.frame(spectrum.analyze(silence)) == dark)
        }
        var builtins = Preset.originals
        for i in builtins.indices {
            builtins[i].enabled = false
            builtins[i].visible = false
        }
        let bands = [0xFF0000, 0x00FF00, 0x0000FF]
        builtins[4].bands = bands
        let stored = try JSONEncoder().encode(builtins)
        let restored = Preset.restored(try JSONDecoder().decode([Preset].self, from: stored))
        precondition(restored[0] == .standard && restored.dropFirst().allSatisfy { !$0.enabled && !$0.visible })
        precondition(restored[4].bands == bands && restored[4].isEqualizer)
        for direction in Direction.allCases {
            var preset = restored[4]
            preset.direction = direction
            preset.background = 0x112233
            let copy = try JSONDecoder().decode(Preset.self, from: JSONEncoder().encode(preset))
            precondition(Preset.restored([copy])[4] == preset)
            for amount: Float in [0, 0.5, 1] {
                let lit = Spectrum.frame(Array(repeating: amount, count: 21), preset: preset)
                for key in keys {
                    let index: Int
                    switch direction {
                    case .up: index = (5-key.row)*7
                    case .down: index = key.row*7
                    case .right: index = key.column*2
                    case .left: index = (20-key.column)*2
                    }
                    let start = 8+3*key.id
                    if Float(index) >= amount*42 {
                        precondition(Array(lit[start..<start+3]) == [17,34,51])
                    } else if index == 20 && amount == 0.5 {
                        precondition(Array(lit[start..<start+3]) == [9,145,26])
                    } else {
                        precondition(lit[start+index/14] == 255)
                    }
                }
            }
        }
        let audio = Equalizer()
        let signal = silence.indices.map { sinf(Float($0) * 0.25) }
        for chunk in [Array(signal.prefix(512)), Array(signal.dropFirst(512))] {
            chunk.withUnsafeBufferPointer { audio.append($0) }
        }
        var reference = Spectrum()
        let expected = Spectrum.frame(reference.analyze(signal))
        precondition(Spectrum.frame(audio.readLevels()) == expected && expected != dark)
        (silence + signal).withUnsafeBufferPointer { audio.append($0) }
        precondition(Spectrum.frame(audio.readLevels()) == expected)
        for _ in 0..<16 { _ = Spectrum.frame(audio.readLevels()) }
        precondition(Spectrum.frame(audio.readLevels()) == dark)
        audio.stop()
        audio.stop()
        print("HID, spectrum and audio buffer checks passed")
    }
}
