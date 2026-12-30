import UniformTypeIdentifiers
import ImageIO
import SwiftUI
import AppKit
private typealias LocalState<Value> = SwiftUI.State<Value>

struct PresetLabel: View {
    let preset: Preset
    static let texas: NSImage = {
        let image = NSImage(size: NSSize(width: 21, height: 14), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            NSColor(srgbRed: 0.75, green: 0.05, blue: 0.19, alpha: 1).setFill()
            NSRect(x: 7,y: 0,width: 14,height: 7).fill()
            NSColor(srgbRed: 0, green: 0.18, blue: 0.4, alpha: 1).setFill()
            NSRect(x: 0,y: 0,width: 7,height: 14).fill()
            let star = NSBezierPath()
            for i in 0..<10 {
                let angle = Double(i) * .pi / 5
                let radius = i.isMultiple(of: 2) ? 3.1 : 1.2
                let point = NSPoint(x: 3.5 + sin(angle)*radius, y: 7 + cos(angle)*radius)
                if i == 0 { star.move(to: point) } else { star.line(to: point) }
            }
            star.close()
            NSColor.white.setFill()
            star.fill()
            return true
        }
        return image
    }()
    var body: some View {
        HStack(spacing: 8) {
            Group {
                switch preset.icon {
                case "custom":
                    if let icon = preset.menuImage { Image(nsImage: icon) }
                case "": Color.clear
                case "🇺🇦", "🇺🇸": Text(preset.icon).font(.system(size: 16))
                case "Texas": Image(nsImage: Self.texas)
                default: Image(systemName: preset.icon)
                }
            }.frame(width: 22, height: 20)
            Text(preset.name).lineLimit(1)
        }
    }
}

extension Color {
    init(rgb: Int) {
        self.init(.sRGB, red: Double(rgb >> 16 & 255)/255,
                  green: Double(rgb >> 8 & 255)/255, blue: Double(rgb & 255)/255)
    }
    var rgb: Int {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return 0 }
        func byte(_ v: CGFloat) -> Int { Int((min(1,max(0,v))*255).rounded()) }
        return byte(c.redComponent)*65536 + byte(c.greenComponent)*256 + byte(c.blueComponent)
    }
}

struct KeyBoardView: View {
    let colors: [Int]
    let mode: PaintMode
    let paint: (Keycap) -> Void
    @LocalState private var hover: Keycap?
    private func highlighted(_ key: Keycap) -> Bool {
        guard let hover else { return false }
        return mode == .all || key.id == hover.id || (mode == .row && key.row == hover.row)
            || (mode == .column && key.column == hover.column)
    }

    var body: some View {
        GeometryReader { proxy in
            let unit = proxy.size.width / 22.5
            ZStack(alignment: .topLeading) {
                Color.clear
                ForEach(Keycap.keys) { key in
                    let rgb = colors[key.id]
                    let brightness = (rgb >> 16 & 255)*3 + (rgb >> 8 & 255)*6 + (rgb & 255)
                    Button { paint(key) } label: {
                        Text(key.label)
                            .font(.system(size: key.label.count > 3 ? 9 : 11, weight: .semibold))
                            .minimumScaleFactor(0.65).lineLimit(1)
                            .foregroundStyle(brightness > 1420 ? Color.black : Color.white)
                            .frame(width: unit*key.width-3, height: unit*key.height-3)
                            .background(Color(rgb: rgb).gradient, in: RoundedRectangle(cornerRadius: 5))
                            .overlay(RoundedRectangle(cornerRadius: 5)
                                .strokeBorder(.white.opacity(highlighted(key) ? 1 : 0.23),
                                              lineWidth: highlighted(key) ? 2.5 : 1))
                    }
                    .buttonStyle(.plain)
                    .onHover { inside in hover = inside ? key : nil }
                    .accessibilityLabel(key.label + ", " + String(format: "#%06X", rgb))
                    .offset(x: unit*key.x, y: unit*(Double(key.row)+(key.row == 0 ? 0 : 0.28)))
                }
            }
        }
        .aspectRatio(22.5/6.28, contentMode: .fit)
        .padding(12)
        .background(Color(white: 0.105), in: RoundedRectangle(cornerRadius: 13))
    }
}

struct PresetEditor: View {
    let active: Bool
    @ObservedObject var controller: Controller
    @LocalState private var drafts: [Preset] = []
    @LocalState private var selection = "default"
    @LocalState private var mode = PaintMode.key
    @LocalState private var brush = 0x19D3AB
    @LocalState private var removing = false
    @LocalState private var error: String?
    @LocalState private var loaded = false
    @LocalState private var levels = [Float](repeating: 0, count: 21)
    @LocalState private var audioStatus = "Starting system audio…"
    @LocalState private var windowVisible = false
    private var current: Preset {
        drafts.first { $0.id == selection } ?? .standard
    }
    private var saved: Preset? { controller.library.first { $0.id == selection } }
    private var dirty: Bool { current.id != "default" && current != saved }
    private var valid: Bool {
        let name = current.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && !drafts.contains {
            $0.id != selection && $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                .localizedCaseInsensitiveCompare(name) == .orderedSame
        }
    }

    private func change(_ action: (inout Preset) -> Void) {
        if let i = drafts.firstIndex(where: { $0.id == selection }) { action(&drafts[i]) }
    }

    private func field<T>(_ key: WritableKeyPath<Preset,T>) -> Binding<T> {
        Binding(get: { current[keyPath:key] }, set: { value in change { $0[keyPath:key] = value } })
    }

    private var preview: [Int] {
        if !current.builtIn { return current.colors }
        let frame: [UInt8]
        if current.isEqualizer {
            frame = Spectrum.frame(levels, preset: current)
        } else if let data = try? Keyboard.loadFrame(current) { frame = data }
        else { return [] }
        return (0..<126).map { i -> Int in
            let p = 8+3*i
            return Int(frame[p])*65536 + Int(frame[p+1])*256 + Int(frame[p+2])
        }
    }

    private func add() {
        var number = 1
        while drafts.contains(where: { $0.name == "Preset \(number)" }) { number += 1 }
        var item = Preset(name: "Preset \(number)")
        if preview.count == 126 { item.colors = preview }
        drafts.append(item)
        selection = item.id
    }

    private func save() {
        guard dirty, valid else { return }
        change { $0.name = $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }
        var items = controller.library
        if let i = items.firstIndex(where: { $0.id == selection }) { items[i] = current }
        else { items.append(current) }
        do { try controller.store(items) } catch { self.error = error.localizedDescription }
    }

    private func remove() {
        guard !current.builtIn else { return }
        do {
            try controller.store(controller.library.filter { $0.id != selection })
            if controller.selected?.id == selection { controller.select(nil) }
            drafts.removeAll { $0.id == selection }
            selection = "default"
        } catch { self.error = error.localizedDescription }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(selection: $selection) {
                    ForEach([true, false], id: \.self) { builtIn in
                        Section(builtIn ? "Built-in" : "My Presets") {
                            ForEach(drafts.filter { $0.builtIn == builtIn }) { item in
                                HStack(spacing: 4) {
                                    PresetLabel(preset: item)
                                    Spacer(minLength: 0)
                                    if !item.enabled { Image(systemName: "pause.circle") }
                                    if !item.visible { Image(systemName: "eye.slash") }
                                    if !controller.library.contains(item) { Text("•").help("Unsaved") }
                                }.tag(item.id)
                            }
                        }
                    }
                }.listStyle(.sidebar)
                Divider()
                HStack(spacing: 12) {
                    Button { add() } label: { Image(systemName: "plus") }.help("New preset using these colors")
                    Divider().frame(height: 14)
                    Button { removing = true } label: { Image(systemName: "minus") }
                        .disabled(current.builtIn).help("Delete preset")
                    Spacer()
                }.buttonStyle(.borderless).padding(12)
            }.frame(width: 216).background(.bar)
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(current.builtIn ? current.name : "Edit Preset").font(.title2.bold())
                    Spacer()
                    if current.builtIn { Label("Built-in",systemImage:"lock.fill").foregroundStyle(.secondary) }
                    if dirty { Text("Unsaved changes").foregroundStyle(.secondary) }
                }
                if !current.builtIn { properties }
                if current.id != "default" { availability }
                Divider()
                if current.isEqualizer {
                    Picker("Direction", selection: Binding(
                        get: { current.direction ?? .up },
                        set: { value in change { $0.direction = value } })) {
                        ForEach(Direction.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden()
                    HStack {
                        ForEach(0..<3, id: \.self) { i in
                            ColorPicker(["Low", "Mid", "High"][i], selection: Binding(
                                get: { Color(rgb: (current.bands ?? Preset.defaultBands)[i]) },
                                set: { color in change { $0.bands?[i] = color.rgb } }),
                                supportsOpacity: false).frame(maxWidth: .infinity)
                        }
                        Divider().frame(height: 18)
                        ColorPicker("Background", selection: Binding(
                            get: { Color(rgb: current.background ?? 0) },
                            set: { color in change { $0.background = color.rgb } }),
                            supportsOpacity: false).frame(maxWidth: .infinity)
                    }
                } else if !current.builtIn { tools }
                let colors = preview
                if !colors.isEmpty {
                    KeyBoardView(colors: colors, mode: mode) { key in
                        change { $0.paint(brush, at: key, mode: mode) }
                    }.allowsHitTesting(!current.builtIn)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "keyboard").font(.system(size: 48, weight: .light))
                            .foregroundStyle(.secondary)
                        Text("Keyboard lighting").font(.title3.weight(.semibold))
                        Text("Use the lighting selected on your keyboard.")
                            .foregroundStyle(.secondary)
                        Button("Create a Preset…") { add() }.padding(.top, 8)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if current.isEqualizer {
                    Label(audioStatus, systemImage: "waveform").foregroundStyle(.secondary)
                } else if current.id == "default" {
                    EmptyView()
                } else if current.builtIn {
                    Text("Click + to create a copy with these colors.").foregroundStyle(.secondary)
                } else if !valid {
                    Text("Choose a unique, nonempty preset name.").foregroundStyle(.red)
                } else {
                    Text("Choose a color and click a key. Apply previews on USB. Save keeps the preset on this Mac.")
                        .foregroundStyle(.secondary)
                }
                if current.id != "default" { Spacer(minLength: 0) }
                Divider()
                HStack {
                    if let error { Text(error).foregroundStyle(.red) }
                    Spacer()
                    Button("Apply") { controller.select(current) }.disabled(!current.enabled)
                    if current.id != "default" {
                        Button("Save") { save() }.disabled(!dirty || !valid).keyboardShortcut("s")
                            .buttonStyle(.borderedProminent)
                    }
                }
            }.padding(22).frame(width: 826)
        }.frame(height: 610)
        .background(WindowVisibility(visible: $windowVisible))
        .task(id: active && current.isEqualizer && windowVisible) {
            guard active && current.isEqualizer && windowVisible else { return }
            levels = Array(repeating: 0, count: 21)
            audioStatus = "Starting system audio…"
            let source = AudioSource.shared
            do {
                try await Task.detached { try source.acquire() }.value
                defer { Task.detached { source.release() } }
                while !Task.isCancelled {
                    levels = await Task.detached { source.levels() }.value
                    audioStatus = levels.contains(where: { $0 > 0 })
                        ? "Live system audio · Apply to show these settings on the keyboard."
                        : "Waiting for system audio…"
                    try await Task.sleep(for: .milliseconds(40))
                }
            } catch is CancellationError {
            } catch LightingError.failure(let message) {
                audioStatus = message
            } catch {
                audioStatus = error.localizedDescription
            }
        }
        .onAppear {
            if !loaded { drafts = controller.library; loaded = true }
        }
        .alert("Delete “\(current.name)”?", isPresented: $removing) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { remove() }
        }
    }

    private func chooseIcon() {
        let panel = NSOpenPanel()
        panel.title = "Choose a menu icon"
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .gif, .webP, .icns, .ico]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let png = Preset.thumbnail(source) else {
            let alert = NSAlert()
            alert.messageText = "Couldn’t read this image"
            alert.informativeText = "Try another file, such as a PNG or JPEG."
            alert.runModal()
            return
        }
        change { $0.iconPNG = png; $0.icon = "custom" }
    }

    private var properties: some View {
        VStack(spacing: 12) {
            HStack {
                TextField("Preset name", text: field(\.name)).textFieldStyle(.roundedBorder)
                Picker("Icon",selection: Binding(get: { current.icon }, set: { icon in
                    change { $0.icon = icon; if icon != "custom" { $0.iconPNG = nil } }
                })) {
                    if let image = current.menuImage {
                        Label { Text("Custom") } icon: { Image(nsImage: image) }.tag("custom")
                    }
                    Text("None").tag("")
                    ForEach(["star.fill","bolt.fill","heart.fill","flame.fill","moon.fill","sun.max.fill",
                             "sparkles","leaf.fill","gamecontroller.fill","music.note","paintpalette.fill"], id: \.self) {
                        Image(systemName:$0).tag($0)
                    }
                }.frame(width: 156)
                if let icon = current.menuImage {
                    Image(nsImage: icon).accessibilityLabel("Menu icon preview")
                }
                Button(current.iconPNG == nil ? "Choose Image…" : "Replace Image…") { chooseIcon() }
                if current.iconPNG != nil {
                    Button { change { $0.iconPNG = nil; $0.icon = "" } } label: {
                        Image(systemName: "xmark.circle.fill")
                    }.buttonStyle(.borderless).help("Remove image")
                }
            }
        }
    }

    private var availability: some View {
            HStack {
                Picker("Status",selection: field(\.enabled)) {
                    Text("Enabled").tag(true)
                    Text("Disabled").tag(false)
                }.frame(width: 180)
                Spacer()
                Toggle("Show in menu", isOn: field(\.visible)).toggleStyle(.checkbox)
            }
    }

    private var tools: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Paint",selection: $mode) {
                ForEach(PaintMode.allCases,id: \.self) { Text($0.rawValue) }
            }.pickerStyle(.segmented).labelsHidden()
            HStack(spacing: 10) {
                ColorPicker("Color",selection: Binding(get: { Color(rgb: brush) },set: { brush = $0.rgb }),
                            supportsOpacity: false)
                Text(String(format:"#%06X",brush)).font(.body.monospaced())
                Divider().frame(height: 18)
                ForEach([0xFF3048,0xFF8226,0xFFC000,0x55DF45,0x19D3AB,0x00BBFF,0x0053EE,0x914CFF,0xFF56AB,0xFFFFFF,0],id: \.self) { rgb in
                    Button { brush = rgb } label: {
                        Circle().fill(Color(rgb: rgb)).frame(width: 21,height: 21)
                            .overlay(Circle().stroke(.secondary.opacity(0.5)))
                            .padding(2).overlay(Circle().stroke(Color.accentColor,lineWidth: brush == rgb ? 2 : 0))
                    }.buttonStyle(.plain).help(String(format:"#%06X",rgb))
                }
            }
        }
    }
}

// Settings can stay in memory after closing. Stop previewing when its window is hidden.
private struct WindowVisibility: NSViewRepresentable {
    @Binding var visible: Bool
    final class Observer: NSView {
        var update: (Bool) -> Void = { _ in }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                    name: NSWindow.didChangeOcclusionStateNotification, object: window)
                NotificationCenter.default.addObserver(self, selector: #selector(closed),
                    name: NSWindow.willCloseNotification, object: window)
            }
            DispatchQueue.main.async { [weak self] in self?.refresh() }
        }
        @objc func refresh() { update(window?.occlusionState.contains(.visible) == true) }
        @objc func closed() { update(false) }
    }
    func makeNSView(context: Context) -> Observer {
        let observer = Observer()
        observer.update = { visible = $0 }
        return observer
    }
    func updateNSView(_ view: Observer, context: Context) {}
}

import ServiceManagement

struct HorusSettings: View {
    @ObservedObject var controller: Controller
    @LocalState private var general = false
    var body: some View {
        VStack(spacing: 0) {
            Picker("Settings", selection: $general) {
                Text("Presets").tag(false)
                Text("General").tag(true)
            }
            .labelsHidden().pickerStyle(.segmented).frame(width: 240).padding(.vertical, 14)
            Divider()
            ZStack {
                PresetEditor(active: !general, controller: controller)
                    .opacity(general ? 0 : 1).disabled(general).accessibilityHidden(general)
                if general { GeneralSettings() }
            }.frame(width: 1043, height: 610)
        }.fixedSize()
    }
}

private struct GeneralSettings: View {
    @LocalState private var status = SMAppService.mainApp.status
    @LocalState private var failure: String?

    private func changeLogin(_ enabled: Bool) {
        let service = SMAppService.mainApp
        failure = nil
        defer { status = service.status }
        do {
            if enabled { try service.register() }
            else { try service.unregister() }
        } catch {
            failure = error.localizedDescription
        }
    }

    var body: some View {
        Form {
            Section("Startup") {
                Toggle("Launch Horus at login", isOn: Binding(
                    get: { status == .enabled || status == .requiresApproval },
                    set: changeLogin)).toggleStyle(.checkbox)
                Text("Start Horus in the menu bar when you sign in to your Mac.")
                    .foregroundStyle(.secondary)
                if status == .requiresApproval {
                    Text("Pending approval in System Settings → General → Login Items.")
                    Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                }
                if let failure { Text(failure).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
        .onAppear { status = SMAppService.mainApp.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = SMAppService.mainApp.status
        }
    }
}
