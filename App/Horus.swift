import IOKit.hid
import SwiftUI
import AppKit

@MainActor
final class Controller: ObservableObject {
    @Published private(set) var selected: Preset?
    @Published private(set) var library = Preset.load()

    func store(_ presets: [Preset]) throws {
        let data = try JSONEncoder().encode(presets)
        UserDefaults.standard.set(data, forKey: Preset.storageKey)
        let libraryBefore = library
        library = presets
        if let active = selected,
           presets.contains(where: { $0.id == active.id && !$0.enabled }) ||
           (libraryBefore.contains(where: { $0.id == active.id }) && !presets.contains(where: { $0.id == active.id })) {
            select(nil)
        }
    }

    private var worker: Task<Void, Error>?
    private var quitting = false
    private var offeredSettings = false

    func select(_ preset: Preset?) {
        selected = preset?.id == "default" ? nil : preset
        if let worker { worker.cancel() }
        else { start() }
    }

    private func start() {
        guard let preset = selected else { return }
        let task = Task.detached { try await Keyboard.run(preset) }
        worker = task
        Task {
            let result = await task.result
            worker = nil
            if quitting { NSApp.terminate(nil); return }
            switch result {
            case .success: start()
            case .failure(let error):
                selected = nil
                showError(error)
            }
        }
    }

    private func showError(_ error: Error) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        switch error {
        case LightingError.permission:
            let granted = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
            if !granted && !offeredSettings {
                offeredSettings = true
                offerSettings(alert)
                return
            }
            alert.messageText = "Keyboard access failed"
            alert.informativeText = (granted ? "Input Monitoring is enabled." : "Horus still cannot confirm access.") +
                " Reconnect the USB cable and restart Horus. If this persists, check that the enabled entry is for this copy of Horus."
        case LightingError.failure(let reason):
            alert.messageText = "Lighting stopped"
            alert.informativeText = reason
        default:
            alert.messageText = error.localizedDescription
        }
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func offerSettings(_ alert: NSAlert) {
        alert.messageText = "Open Input Monitoring for Horus?"
        alert.informativeText = """
        macOS blocked access to the keyboard. To try again, enable Horus in System Settings → Privacy & Security → Input Monitoring. If Horus is missing, use + to add it.

        This permission allows an app to monitor keyboard input across apps. Horus uses it to control lighting. After granting access, quit and reopen Horus, then select a preset.
        """
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let pane = "x-apple.systempreferences:com.apple.preference.security"
        for suffix in ["?Privacy_ListenEvent", "?Privacy"] {
            if let url = URL(string: pane + suffix), NSWorkspace.shared.open(url) { return }
        }
        let fallback = NSAlert()
        fallback.messageText = "Couldn’t open System Settings"
        fallback.informativeText = "Open System Settings → Privacy & Security → Input Monitoring manually."
        fallback.runModal()
    }

    func quit() {
        quitting = true
        if worker == nil { NSApp.terminate(nil) }
        else { select(nil) }
    }
}

@main
struct Horus: App {
    @NSApplicationDelegateAdaptor(MenuDelegate.self) private var delegate
    var body: some Scene {
        Settings { HorusSettings(controller: delegate.controller) }
    }
}

@MainActor
final class MenuDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let controller = Controller()
    private var statusItem: NSStatusItem?
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: "Horus")
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
        statusItem = item
        menuNeedsUpdate(menu)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle: "Presets", action: nil, keyEquivalent: "").isEnabled = false
        for preset in controller.library where preset.visible {
            let item = menu.addItem(withTitle: preset.name, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = preset.id
            item.isEnabled = preset.enabled
            item.state = (controller.selected?.id ?? "default") == preset.id ? .on : .off
            switch preset.icon {
            case "": break
            case "🇺🇦", "🇺🇸":
                let flag = preset.icon
                item.image = NSImage(size: NSSize(width: 21, height: 18), flipped: false) { rect in
                    let text = NSAttributedString(string: flag, attributes: [.font: NSFont.systemFont(ofSize: 16)])
                    text.draw(at: NSPoint(x: rect.midX - text.size().width/2, y: rect.midY - text.size().height/2))
                    return true
                }
            case "custom": item.image = preset.menuImage
            case "Texas": item.image = PresetLabel.texas
            default:
                item.image = NSImage(systemSymbolName: preset.icon, accessibilityDescription: preset.name)?
                    .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
            }
            if #available(macOS 27.0, *), item.image != nil {
                item.preferredImageVisibility = .visible
            }
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(settings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Quit", action: #selector(quit), keyEquivalent: "q").target = self
    }

    @objc private func choose(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let preset = controller.library.first(where: { $0.id == id && $0.enabled }) else { return }
        controller.select(controller.selected?.id == id ? nil : preset)
    }

    @objc private func settings() {
        if window == nil {
            let host = NSHostingController(rootView: HorusSettings(controller: controller))
            let panel = NSWindow(contentViewController: host)
            panel.title = "Horus Settings"
            panel.styleMask = [.titled, .closable, .miniaturizable]
            panel.isReleasedWhenClosed = false
            panel.center()
            window = panel
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    @objc private func quit() { controller.quit() }
}
