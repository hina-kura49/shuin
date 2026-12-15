// Shuin.app: a to-do list that pops up in the middle of the screen when you tap ⌘⇧ (or press ⌃⇧T), like Raycast,
// and hides again with Esc or when you click elsewhere (app/Panel.swift is what it shows).
// It runs the bundled `shuin json` every few seconds, so to-dos that Claude Code (or you, in a
// terminal) add with `shuin add` show up right away. It can also show a count in the menu bar
// (off by default). Every 30 seconds it asks `shuin remind` for deadlines that have come and
// shows a notification for each.
import AppKit
import ApplicationServices
import os
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI
import UserNotifications

let refreshSeconds: TimeInterval = 3
let remindSeconds: TimeInterval = 30
let linearSeconds: TimeInterval = 300
let loginAskedKey = "loginItemRegistered"
let menuBarKey = "showMenuBarItem"
let welcomedKey = "shuinTutorialOffered"
let accessibilityAskedKey = "accessibilityAsked"
/// Read with: log show --last 10m --predicate 'subsystem == "com.github.hina-kura49.shuin"'
let logger = Logger(subsystem: "com.github.hina-kura49.shuin", category: "app")

/// A borderless floating window that can take keys without making Shuin the active app,
/// so the app you were in stays in front behind it (as Raycast does).
final class LauncherPanel: NSPanel {
    init(content: NSView) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: Look.width, height: Look.height),
                   styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView], backing: .buffered, defer: false)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        standardWindowButton(.closeButton)?.isHidden = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
        isMovableByWindowBackground = true
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        appearance = NSAppearance(named: .darkAqua)  // the surface is always black

        // A plain, solid container. Not an NSVisualEffectView: content inside one is drawn "vibrant"
        // (blended with what is behind), which made the text and colours look matte and muddy.
        let base = NSView()
        base.wantsLayer = true
        base.layer?.cornerRadius = Look.radius
        base.layer?.cornerCurve = .continuous
        base.layer?.masksToBounds = true
        base.layer?.borderWidth = 0.5
        base.layer?.borderColor = NSColor.separatorColor.cgColor
        content.translatesAutoresizingMaskIntoConstraints = false
        base.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: base.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: base.trailingAnchor),
            content.topAnchor.constraint(equalTo: base.topAnchor),
            content.bottomAnchor.constraint(equalTo: base.bottomAnchor),
        ])
        contentView = base
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// Centered on the screen with the mouse, a little above the middle.
    func placeOnActiveScreen() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let f = screen?.visibleFrame else { return }
        // never taller than the screen; a little above the middle, but never off its top
        let h = min(Look.height, f.height - 60)
        if frame.height != h { setContentSize(NSSize(width: frame.width, height: h)) }
        let y = min(f.minY + f.height * 0.62 - h / 2, f.maxY - h - 24)
        setFrameOrigin(NSPoint(x: f.midX - frame.width / 2, y: max(f.minY + 12, y)))
    }
}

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

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    private var item: NSStatusItem?
    private var panel: LauncherPanel!
    private var showingAlert = false
    private var timers: [Timer] = []
    private var model: AppModel!
    private var keyMonitor: Any?
    private var globalMonitor: Any?
    private var tap = ModifierTap()
    private var trustPoll: Timer?
    private var hotKey: EventHotKeyRef?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // shown in the menu bar unless turned off (⌘K → menu bar)
        UserDefaults.standard.register(defaults: [menuBarKey: true])
        installEditMenu()
        let cliPath = Bundle.main.url(forAuxiliaryExecutable: "shuin-cli")?.path
            ?? (NSHomeDirectory() + "/.cargo/bin/shuin")
        model = AppModel(cliPath: cliPath)
        model.onChange = { [weak self] in self?.updateTitle() }
        model.close = { [weak self] in self?.hidePanel() }

        let actions = PanelActions(
            linearSettings: { [weak self] in self?.linearSettings() },
            copyInstructions: { [weak self] in self?.copyInstructions() },
            revealFile: { [weak self] in self?.revealFile() },
            loginEnabled: { SMAppService.mainApp.status == .enabled },
            toggleLogin: {
                let svc = SMAppService.mainApp
                if svc.status == .enabled { try? svc.unregister() } else { try? svc.register() }
            },
            menuBarShown: { UserDefaults.standard.bool(forKey: menuBarKey) },
            toggleMenuBar: { [weak self] in
                let d = UserDefaults.standard
                d.set(!d.bool(forKey: menuBarKey), forKey: menuBarKey)
                self?.syncMenuBarItem()
            })
        panel = LauncherPanel(content: NSHostingView(rootView: PanelView(model: model, actions: actions)))
        panel.delegate = self
        syncMenuBarItem()

        UNUserNotificationCenter.current().delegate = self
        registerHotKey()
        // While the panel is open, keys go to the model first (j/k, Tab, Esc …)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] e in
            guard let self else { return e }
            if e.type == .keyUp {
                if self.panel.isVisible { self.model.handleKeyUp(e) }
                return e
            }
            if self.feedTap(e) { return e }
            guard e.type == .keyDown, self.panel.isVisible else { return e }
            // a text field the model does not know about (clicked into) gets its keys
            let typing = self.panel.firstResponder is NSText
            // ⌃V pastes too (⌘V goes through the Edit menu)
            if typing, e.modifierFlags.intersection([.command, .control, .option]) == [.control],
               e.charactersIgnoringModifiers == "v" {
                NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
                return nil
            }
            let handled = self.model.handleKey(e, typing: typing)
            logger.debug("key \(e.keyCode) handled=\(handled) focus=\(String(describing: self.model.focus)) typing=\(typing)")
            return handled ? nil : e
        }
        registerLoginItemOnce()
        startModifierTap(prompt: !UserDefaults.standard.bool(forKey: accessibilityAskedKey))
        UserDefaults.standard.set(true, forKey: accessibilityAskedKey)
        model.runCommand = { [weak self] c in self?.run(c) }
        // The first time, show the window so it is clear where the app went (there is no menu bar item)
        if !UserDefaults.standard.bool(forKey: welcomedKey) {
            UserDefaults.standard.set(true, forKey: welcomedKey)
            // with the keys on show, so it is clear how to use it
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.showPanel(); self.model.startTutorial() }
        }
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

    /// Opening the app again (from Finder, Spotlight or Raycast) shows the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPanel()
        return false
    }

    private func syncMenuBarItem() {
        if UserDefaults.standard.bool(forKey: menuBarKey) {
            if item == nil {
                let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                it.button?.target = self
                it.button?.action = #selector(statusItemClicked)
                it.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
                it.button?.toolTip = tr("Shuin (⌘⇧ or ⌃⇧T). Right-click for settings.", "Shuin（⌘⇧ か ⌃⇧T）。右クリックで設定")
                item = it
            }
            item?.button?.image = menuBarLogo()
            item?.button?.imagePosition = .imageLeading
            item?.button?.title = ""
            updateTitle()
        } else if let it = item {
            NSStatusBar.system.removeStatusItem(it)
            item = nil
        }
    }

    /// The logo (two bands rising to the right) as a template image, so it takes the menu bar's colour.
    private func menuBarLogo() -> NSImage {
        let img = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in
            NSColor.black.set()
            // like the logo: the outer corners (top left, bottom right) are round
            let r: CGFloat = 2.6
            let lower = NSBezierPath()
            lower.move(to: NSPoint(x: 2, y: 1))
            lower.line(to: NSPoint(x: 14 - r, y: 1 + 3.4 * (12 - r) / 12))
            lower.curve(to: NSPoint(x: 14, y: 4.4 + r), controlPoint1: NSPoint(x: 14, y: 4.4), controlPoint2: NSPoint(x: 14, y: 4.4))
            lower.line(to: NSPoint(x: 14, y: 8.8))
            lower.line(to: NSPoint(x: 2, y: 5.4))
            lower.close()
            lower.fill()
            let upper = NSBezierPath()
            upper.move(to: NSPoint(x: 2, y: 6.8))
            upper.line(to: NSPoint(x: 14, y: 10.2))
            upper.line(to: NSPoint(x: 14, y: 14.6))
            upper.line(to: NSPoint(x: 2 + r, y: 11.2 + 3.4 * r / 12))
            upper.curve(to: NSPoint(x: 2, y: 11.2 - r), controlPoint1: NSPoint(x: 2, y: 11.2), controlPoint2: NSPoint(x: 2, y: 11.2))
            upper.close()
            upper.fill()
            return true
        }
        img.isTemplate = true
        return img
    }

    private func updateTitle() {
        guard let item else { return }
        let title = model.failed ? "?" :
            barTitle(model.snapshot, model.options, linearCount: model.hasLinearKey ? model.linear.count : nil)
        guard item.button?.title != title else { return }
        let attr = NSMutableAttributedString(string: title, attributes: [.font: NSFont.menuBarFont(ofSize: 0)])
        item.button?.attributedTitle = attr
    }

    /// Click: open or close the window. Right-click (or ⌃-click): a menu with the settings.
    @objc func statusItemClicked() {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true {
            let m = NSMenu()
            func add(_ title: String, _ open: @escaping () -> Void) {
                let i = NSMenuItem(title: title, action: #selector(menuAction(_:)), keyEquivalent: "")
                i.target = self
                i.representedObject = open
                m.addItem(i)
            }
            add(tr("Open Shuin", "Shuin を開く")) { self.showPanel() }
            add(tr("New to-do", "新しく作る")) { self.showPanel(); self.model.startNew() }
            m.addItem(.separator())
            add(tr("Statuses…", "ステータスの設定…")) { self.showPanel(); self.model.openSettings() }
            add(tr("Sort…", "並び替え…")) { self.showPanel(); self.model.openSort() }
            add(tr("Linear…", "Linear の設定…")) { self.run(.linear) }
            add(tr("All commands…", "コマンドの一覧…")) { self.showPanel(); self.model.openPalette() }
            m.addItem(.separator())
            add(tr("Quit Shuin", "Shuin を終了")) { NSApp.terminate(nil) }
            item?.menu = m
            item?.button?.performClick(nil)
            item?.menu = nil
        } else {
            togglePanel()
        }
    }

    @objc private func menuAction(_ sender: NSMenuItem) {
        (sender.representedObject as? () -> Void)?()
    }

    @objc func togglePanel() {
        panel.isVisible ? hidePanel() : showPanel()
    }

    func showPanel() {
        model.refresh()
        model.refreshLinear()
        model.opened()
        panel.placeOnActiveScreen()
        // Bring Shuin forward so the window surely gets the keys (h/j/k/l); hiding gives the
        // previous app its place back.
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        logger.info("show: key=\(self.panel.isKeyWindow) trusted=\(AXIsProcessTrusted())")
        // start in the list, not in the input AppKit picks by itself
        DispatchQueue.main.async { self.panel.makeFirstResponder(nil) }
    }

    func hidePanel() {
        model.willHide()
        panel.orderOut(nil)
        NSApp.hide(nil)  // give the previous app its place back
    }

    /// Clicking anywhere else hides it, as Raycast does.
    func windowDidResignKey(_ notification: Notification) {
        guard !showingAlert else { return }
        hidePanel()
    }

    // MARK: ⌘⇧ alone

    /// Feed a key event to the ⌘⇧ tap recognizer. Returns true when it was a flags change (already handled).
    private func feedTap(_ e: NSEvent) -> Bool {
        if e.type == .keyDown { tap.keyDown(); return false }
        let f = e.modifierFlags
        let fire = tap.flagsChanged(command: f.contains(.command), shift: f.contains(.shift),
                                    other: !f.intersection([.control, .option, .capsLock, .function]).isEmpty,
                                    at: e.timestamp,
                                    keyDownAgo: CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown))
        if fire {
            logger.info("⌘⇧ tap")
            DispatchQueue.main.async { self.togglePanel() }
        }
        return true
    }

    /// Watching ⌘⇧ in other apps needs the Accessibility permission. Ask once, then wait for it
    /// (a monitor made before the permission is granted never receives anything, so make it after).
    private func startModifierTap(prompt: Bool) {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        if AXIsProcessTrustedWithOptions(opts) {
            installGlobalMonitor()
            return
        }
        trustPoll?.invalidate()
        trustPoll = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] t in
            guard AXIsProcessTrusted() else { return }
            t.invalidate()
            self?.installGlobalMonitor()
        }
    }

    private func installGlobalMonitor() {
        guard globalMonitor == nil else { return }
        logger.info("accessibility granted: watching ⌘⇧")
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] e in
            _ = self?.feedTap(e)
        }
    }

    private func run(_ c: Command) {
        switch c {
        case .linear: linearSettings()
        case .copyInstructions: copyInstructions()
        case .revealFile: hidePanel(); revealFile()
        case .accessibility:
            hidePanel()
            startModifierTap(prompt: true)
            if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(u)
            }
        case .toggleMenuBar:
            let d = UserDefaults.standard
            d.set(!d.bool(forKey: menuBarKey), forKey: menuBarKey)
            syncMenuBarItem()
        case .toggleLogin:
            let svc = SMAppService.mainApp
            if svc.status == .enabled { try? svc.unregister() } else { try? svc.register() }
        case .quit: NSApp.terminate(nil)
        case .help, .tutorial, .new, .spaces, .columns, .refresh: break  // handled by the model
        }
    }

    /// The app has no menu bar of its own (LSUIElement), but ⌘X ⌘C ⌘V ⌘A ⌘Z in text fields work
    /// through the Edit menu's key equivalents, so give it one (never shown).
    private func installEditMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: tr("Quit Shuin", "Shuin を終了"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: tr("Edit", "編集"))
        edit.addItem(withTitle: tr("Undo", "取り消す"), action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: tr("Redo", "やり直す"), action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: tr("Cut", "切り取り"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: tr("Copy", "コピー"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: tr("Paste", "貼り付け"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: tr("Select All", "すべてを選択"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        NSApp.mainMenu = main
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
            // every workspace, not only the one shown
            let spaces = runCLI(model.cliPath, ["space"]).out.split(separator: "\n").map(String.init)
            for sp in spaces.isEmpty ? [mainSpace] : spaces {
                let r = runCLI(model.cliPath, spaceArgs(sp) + ["remind"])
                guard r.ok, let data = r.out.data(using: .utf8),
                      let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]], !list.isEmpty
                else { continue }
                let todos = list.compactMap(Todo.init)
                DispatchQueue.main.async { todos.forEach(self.notify) }
            }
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
        p.arguments = ["-e", "display notification \"\(esc(t.text))\" with title \"Shuin\" subtitle \"\(esc(tr("Deadline", "期限")))\""]
        try? p.run()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }

    // MARK: menu actions

    private func linearSettings() {
        hidePanel()
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = tr("Connect Linear", "Linear をつなぐ")
        alert.informativeText = tr(
            "Paste a personal API key (Linear → Settings → Security & access → Personal API keys). It is kept in your keychain and sent only to api.linear.app. Shuin only reads your assigned issues.",
            "個人の API キーを貼ってください（Linear → Settings → Security & access → Personal API keys）。キーはキーチェーンに保管し、api.linear.app にだけ送ります。Shuin はあなたの担当の課題を読むだけで、Linear を書き換えません。")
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
        let path = runCLI(model.cliPath, spaceArgs(model.space) + ["path"]).out.trimmingCharacters(in: .whitespacesAndNewlines)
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
