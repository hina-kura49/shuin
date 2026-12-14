// TodoBar.app: the to-do list in the menu bar. ⌃⇧T opens it from anywhere.
// It runs the bundled `todobar json` every few seconds, so to-dos that Claude Code (or you, in a
// terminal) add with `todobar add` show up right away. Clicking the menu bar opens a panel
// (app/Panel.swift). Every 30 seconds it asks `todobar remind` for deadlines that have come and
// shows a notification for each.
import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI
import UserNotifications

let refreshSeconds: TimeInterval = 3
let remindSeconds: TimeInterval = 30
let linearSeconds: TimeInterval = 300
let loginAskedKey = "loginItemRegistered"

struct CLIResult {
    let ok: Bool
    let out: String
    let err: String
}

/// Run the CLI and return what it printed.
func runCLI(_ path: String, _ args: [String]) -> CLIResult {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let out = Pipe(), err = Pipe()
    p.standardOutput = out
    p.standardError = err
    do { try p.run() } catch { return CLIResult(ok: false, out: "", err: error.localizedDescription) }
    let o = out.fileHandleForReading.readDataToEndOfFile()
    let e = err.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return CLIResult(ok: p.terminationStatus == 0, out: String(decoding: o, as: UTF8.self),
                     err: String(decoding: e, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private var timers: [Timer] = []
    private var model: AppModel!
    private var keyMonitor: Any?
    private var hotKey: EventHotKeyRef?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let cliPath = Bundle.main.url(forAuxiliaryExecutable: "todobar-cli")?.path
            ?? (NSHomeDirectory() + "/.cargo/bin/todobar")
        model = AppModel(cliPath: cliPath)
        model.onChange = { [weak self] in self?.updateTitle() }
        model.close = { [weak self] in self?.popover.performClose(nil) }

        item.button?.title = "☐"
        item.button?.target = self
        item.button?.action = #selector(togglePanel)

        let actions = PanelActions(
            linearSettings: { [weak self] in self?.linearSettings() },
            copyInstructions: { [weak self] in self?.copyInstructions() },
            revealFile: { [weak self] in self?.revealFile() },
            loginEnabled: { SMAppService.mainApp.status == .enabled },
            toggleLogin: {
                let svc = SMAppService.mainApp
                if svc.status == .enabled { try? svc.unregister() } else { try? svc.register() }
            })
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: PanelView(model: model, actions: actions))

        UNUserNotificationCenter.current().delegate = self
        registerHotKey()
        // While the panel is open, keys go to the model first (j/k, Tab, Esc …)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.popover.isShown else { return e }
            // a text field the model does not know about (clicked into) gets its keys
            let typing = e.window?.firstResponder is NSText
            return self.model.handleKey(e, typing: typing) ? nil : e
        }
        registerLoginItemOnce()
        model.refresh()
        model.refreshLinear()
        remind()
        timers = [
            Timer.scheduledTimer(withTimeInterval: refreshSeconds, repeats: true) { [weak self] _ in self?.model.refresh() },
            Timer.scheduledTimer(withTimeInterval: remindSeconds, repeats: true) { [weak self] _ in self?.remind() },
            Timer.scheduledTimer(withTimeInterval: linearSeconds, repeats: true) { [weak self] _ in
                self?.model.refreshLinear(force: true)
            },
        ]
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.model.refresh()
            self?.remind()
            self?.model.refreshLinear(force: true)
        }
    }

    private func registerLoginItemOnce() {
        guard !UserDefaults.standard.bool(forKey: loginAskedKey) else { return }
        try? SMAppService.mainApp.register()
        UserDefaults.standard.set(true, forKey: loginAskedKey)
    }

    private func updateTitle() {
        let title = model.failed ? "☐ ?" :
            barTitle(model.snapshot, model.options, linearCount: model.hasLinearKey ? model.linear.count : nil)
        guard item.button?.title != title else { return }
        let attr = NSMutableAttributedString(string: title, attributes: [.font: NSFont.menuBarFont(ofSize: 0)])
        // the overdue mark in red
        if let r = title.range(of: #"!\d+"#, options: .regularExpression) {
            attr.addAttribute(.foregroundColor, value: NSColor.systemRed, range: NSRange(r, in: title))
        }
        item.button?.attributedTitle = attr
    }

    @objc private func togglePanel() {
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        guard let button = item.button else { return }
        model.refresh()
        model.refreshLinear()
        model.opened()
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        let win = popover.contentViewController?.view.window
        win?.makeKey()
        // start in the list, not in the add field AppKit picks by itself
        DispatchQueue.main.async { win?.makeFirstResponder(nil) }
    }

    /// ⌃⇧T, from any app. A Carbon hot key needs no Accessibility permission.
    private func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, ctx in
            guard let ctx else { return noErr }
            let me = Unmanaged<AppDelegate>.fromOpaque(ctx).takeUnretainedValue()
            DispatchQueue.main.async { me.togglePanel() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        let id = EventHotKeyID(signature: OSType(0x5444_4F42), id: 1) // "TDOB"
        RegisterEventHotKey(UInt32(kVK_ANSI_T), UInt32(controlKey | shiftKey), id, GetApplicationEventTarget(), 0, &hotKey)
    }

    // MARK: reminders

    private func remind() {
        DispatchQueue.global(qos: .utility).async { [model] in
            guard let model else { return }
            let r = runCLI(model.cliPath, ["remind"])
            guard r.ok, let data = r.out.data(using: .utf8),
                  let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]], !list.isEmpty
            else { return }
            let todos = list.compactMap(Todo.init)
            DispatchQueue.main.async { todos.forEach(self.notify) }
        }
    }

    private func notify(_ t: Todo) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return Self.notifyWithScript(t) }
            let c = UNMutableNotificationContent()
            c.title = t.dueState == .overdue ? tr("Due now", "期限です") : tr("Due today", "今日が期限です")
            c.body = t.text
            c.sound = .default
            center.add(UNNotificationRequest(identifier: "todo-\(t.id)-\(t.dueKey ?? "")", content: c, trigger: nil)) { err in
                if err != nil { Self.notifyWithScript(t) }
            }
        }
    }

    /// Fallback when the app may not post notifications itself (for example an unsigned build).
    private static func notifyWithScript(_ t: Todo) {
        let esc = { (s: String) in s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "display notification \"\(esc(t.text))\" with title \"TodoBar\" subtitle \"\(esc(tr("Deadline", "期限")))\""]
        try? p.run()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }

    // MARK: menu actions

    private func linearSettings() {
        popover.performClose(nil)
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = tr("Connect Linear", "Linear をつなぐ")
        alert.informativeText = tr(
            "Paste a personal API key (Linear → Settings → Security & access → Personal API keys). It is kept in your keychain and sent only to api.linear.app. TodoBar only reads your assigned issues.",
            "個人の API キーを貼ってください（Linear → Settings → Security & access → Personal API keys）。キーはキーチェーンに保管し、api.linear.app にだけ送ります。TodoBar はあなたの担当の課題を読むだけで、Linear を書き換えません。")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 28, width: 320, height: 24))
        field.placeholderString = Linear.loadKey() == nil ? "lin_api_…" : tr("(saved — paste to replace)", "（保存済み・貼ると入れ替え）")
        let cycle = NSButton(checkboxWithTitle: tr("Only the current cycle", "今のサイクルだけ"), target: nil, action: nil)
        cycle.state = UserDefaults.standard.bool(forKey: Linear.activeCycleOnlyKey) ? .on : .off
        cycle.frame = NSRect(x: 0, y: 0, width: 320, height: 20)
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 52))
        box.addSubview(field)
        box.addSubview(cycle)
        alert.accessoryView = box
        alert.addButton(withTitle: tr("Save", "保存"))
        alert.addButton(withTitle: tr("Cancel", "やめる"))
        if Linear.loadKey() != nil { alert.addButton(withTitle: tr("Disconnect", "つなぐのをやめる")) }
        alert.window.initialFirstResponder = field
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let key = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty { Linear.saveKey(key) }
            UserDefaults.standard.set(cycle.state == .on, forKey: Linear.activeCycleOnlyKey)
        case .alertThirdButtonReturn:
            Linear.saveKey(nil)
        default:
            return
        }
        model.refreshLinear(force: true)
    }

    private func copyInstructions() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(claudeInstructions(cliPath: model.cliPath), forType: .string)
    }

    private func revealFile() {
        let path = runCLI(model.cliPath, ["path"]).out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return }
        let url = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
