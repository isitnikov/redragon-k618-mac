import Foundation

enum PaintMode: String, CaseIterable { case all = "All keys", row = "Row", column = "Column", key = "Key" }

struct Keycap: Identifiable {
    let id: Int
    let label: String
    let x, width, height: Double
    var row: Int { id % 6 }
    var column: Int { id / 6 }

    // Positions in key units. The firmware stores LEDs in six-row columns.
    static let keys: [Keycap] = {
        var result: [Keycap] = []
        func group(_ row: Int, _ x: Double, _ names: String, _ columns: [Int],
                   _ widths: [Int: Double] = [:], tall: [Int] = []) {
            var position = x
            let labels = names.split(separator: " ")
            precondition(columns.count == labels.count)
            for (i, column) in columns.enumerated() {
                let width = widths[i] ?? 1
                result.append(Keycap(id: column*6+row, label: String(labels[i]),
                                     x: position, width: width, height: tall.contains(i) ? 2 : 1))
                position += width
            }
        }
        group(0,0,"Esc",[0])
        group(0,2,"F1 F2 F3 F4",[2,3,4,5])
        group(0,6.5,"F5 F6 F7 F8",[6,7,8,9])
        group(0,11,"F9 F10 F11 F12",[10,11,12,13])
        group(0,15.25,"Prt Scr Pause",[14,15,16])
        group(1,0,"` 1 2 3 4 5 6 7 8 9 0 - = ⌫",Array(0...13),[13:2])
        group(2,0,"Tab Q W E R T Y U I O P [ ] \\",Array(0...13),[0:1.5,13:1.5])
        group(3,0,"Caps A S D F G H J K L ; ' Return",Array(0...11)+[13],[0:1.75,12:2.25])
        group(4,0,"Shift Z X C V B N M , . / Shift",Array(0...10)+[13],[0:2.25,11:2.75])
        group(5,0,"Ctrl Win Alt Space Alt Fn ☰ Ctrl",[0,1,2,5,8,9,10,13],
              [0:1.25,1:1.25,2:1.25,3:6.25,4:1.25,5:1.25,6:1.25,7:1.25])
        group(1,15.25,"Ins Home Pg↑",[14,15,16])
        group(2,15.25,"Del End Pg↓",[14,15,16])
        group(4,16.25,"↑",[15])
        group(5,15.25,"← ↓ →",[14,15,16])
        group(1,18.5,"Num / × −",[17,18,19,20])
        group(2,18.5,"7 8 9 +",[17,18,19,20],tall:[3])
        group(3,18.5,"4 5 6",[17,18,19])
        group(4,18.5,"1 2 3 ↵",[17,18,19,20],tall:[3])
        group(5,18.5,"0 .",[17,19],[0:2])
        return result
    }()
}

enum Direction: String, Codable, CaseIterable {
    case up = "↑ Bottom to top", down = "↓ Top to bottom"
    case right = "→ Left to right", left = "← Right to left"
}

struct Preset: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    var name: String
    var icon = ""
    var iconPNG: Data?
    var enabled = true
    var visible = true
    var colors = Array(repeating: 0x2777FF, count: 126)
    static let defaultBands = [0x008CFF, 0x30DB79, 0xFF3048]
    var bands: [Int]?
    var direction: Direction?
    var background: Int?
    var isEqualizer: Bool { id == "equalizer" }
    var builtIn: Bool { UUID(uuidString: id) == nil }
    var argument: String { id }
    static let standard = Preset(id:"default", name:"Default")
    static let equalizer = Preset(id:"equalizer", name:"Equalizer", icon:"waveform", bands:defaultBands)
    static let originals = [standard, Preset(id:"flag",name:"Ukraine",icon:"🇺🇦"),
                            Preset(id:"usa",name:"USA",icon:"🇺🇸"),
                            Preset(id:"texas",name:"Texas",icon:"Texas"), equalizer]
    mutating func paint(_ color: Int, at key: Keycap, mode: PaintMode) {
        for other in Keycap.keys {
            if mode == .all || other.id == key.id || (mode == .row && key.row == other.row)
                || (mode == .column && key.column == other.column) {
                colors[other.id] = color
            }
        }
    }

    func packet() throws -> [UInt8] {
        guard !builtIn, colors.count == 126 else { throw LightingError.failure("Invalid preset.") }
        var bytes = Keyboard.header + [UInt8](repeating: 0, count: 512)
        for key in Keycap.keys {
            for c in 0..<3 {
                bytes[8+3*key.id+c] = UInt8(truncatingIfNeeded: colors[key.id] >> (16-8*c))
            }
        }
        return bytes
    }

    static let storageKey = "customPresets.v1"
    static func restored(_ values: [Preset]) -> [Preset] {
        var items = originals
        for value in values where value.id != standard.id {
            if let i = items.firstIndex(where: { $0.id == value.id }) {
                items[i].enabled = value.enabled
                items[i].visible = value.visible
                if items[i].isEqualizer, let bands = value.bands, bands.count == 3 {
                    items[i].bands = bands
                    items[i].direction = value.direction
                    items[i].background = value.background
                }
            } else if !value.builtIn && value.colors.count == 126 {
                items.append(value)
            }
        }
        return items
    }

    static func load() -> [Preset] {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let values = try? JSONDecoder().decode([Preset].self, from: data) else { return originals }
        return restored(values)
    }
}
