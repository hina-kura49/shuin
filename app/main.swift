// TodoBar.app: shows the to-do list in the menu bar.
// It runs the bundled `todobar json` every few seconds, so items that Claude Code (or you, in a
// terminal) add with `todobar add` show up right away. The bar shows how many are left (and,
// if turned on, the next one); the menu lists them, and clicking one marks it done.
import AppKit
import ServiceManagement

let refreshSeconds: TimeInterval = 3
let loginAskedKey = "loginItemRegistered"
let recentDoneLimit = 5
let showNextKey = "showNextInBar"

/// Run the CLI and return its stdout, or nil when it fails.
@discardableResult
func runCLI(_ path: String, _ args: [String]) -> String? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { return nil }
    return String(data: data, encoding: .utf8)
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var timer: Timer?
    private var snapshot = Snapshot(bar: "☐", todos: [])
    private var failed = false
    let cliPath: String = {
        Bundle.main.url(forAuxiliaryExecutable: "todobar-cli")?.path
            ?? (NSHomeDirectory() + "/.cargo/bin/todobar")
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        item.button?.title = "☐"
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        registerLoginItemOnce()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: refreshSeconds, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.refresh() }
    }

    private func registerLoginItemOnce() {
        guard !UserDefaults.standard.bool(forKey: loginAskedKey) else { return }
        try? SMAppService.mainApp.register()
        UserDefaults.standard.set(true, forKey: loginAskedKey)
    }

    func refresh() {
        DispatchQueue.global(qos: .utility).async { [cliPath] in
            let out = runCLI(cliPath, ["json"])
            DispatchQueue.main.async { self.apply(out) }
        }
    }

    private func apply(_ out: String?) {
        guard let out, let snap = Snapshot.parse(out) else {
            failed = true
            item.button?.title = "☐ ?"
            return
        }
        failed = false
        snapshot = snap
        updateTitle()
    }

    private var showNext: Bool { UserDefaults.standard.bool(forKey: showNextKey) }

    /// Short by default ("☐ 3"); with "Show Next To-Do in Menu Bar" on, the next one too.
    private func updateTitle() {
        let title = showNext ? snapshot.bar : snapshot.compactBar
        if item.button?.title != title { item.button?.title = title }
    }

    /// Run a change in the background, then refresh.
    private func change(_ args: [String]) {
        DispatchQueue.global(qos: .userInitiated).async { [cliPath] in
            runCLI(cliPath, args)
            DispatchQueue.main.async { self.refresh() }
        }
    }

    // Rebuild the menu each time it opens
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if failed {
            menu.addItem(disabled(tr("Could not read the list: ", "一覧を読めませんでした: ") + cliPath))
            menu.addItem(.separator())
        }
        let open = snapshot.open
        if open.isEmpty {
            menu.addItem(disabled(tr("Nothing to do", "やることはありません")))
        } else {
            menu.addItem(disabled(tr("To do (\(open.count)) — click to finish, ⌥ to move to top",
                                     "やること \(open.count) 件 — 押すと完了・⌥ で一番上へ")))
            for t in open {
                let mi = NSMenuItem(title: t.text, action: #selector(finish(_:)), keyEquivalent: "")
                mi.target = self
                mi.tag = t.id
                mi.toolTip = "#\(t.id) \(t.text)"
                menu.addItem(mi)
                let alt = NSMenuItem(title: "↑ " + t.text, action: #selector(moveToTop(_:)), keyEquivalent: "")
                alt.target = self
                alt.tag = t.id
                alt.keyEquivalentModifierMask = .option
                alt.isAlternate = true
                menu.addItem(alt)
            }
        }
        let done = snapshot.recentlyDone(limit: recentDoneLimit)
        if !done.isEmpty {
            menu.addItem(.separator())
            menu.addItem(disabled(tr("Done — click to undo", "終えたもの — 押すと戻す")))
            for t in done {
                let mi = NSMenuItem(title: "✓ " + t.text, action: #selector(reopen(_:)), keyEquivalent: "")
                mi.target = self
                mi.tag = t.id
                menu.addItem(mi)
            }
        }
        menu.addItem(.separator())
        menu.addItem(action(tr("Add To-Do…", "ToDo を足す…"), #selector(addTodo), "n"))
        if snapshot.todos.contains(where: \.done) {
            menu.addItem(action(tr("Clear Finished", "終えたものを片付ける"), #selector(clearDone), ""))
        }
        menu.addItem(action(tr("Copy Instructions for Claude Code", "Claude Code 向けの指示をコピー"),
                            #selector(copyInstructions), ""))
        menu.addItem(action(tr("Show List File in Finder", "一覧のファイルを Finder で見る"), #selector(revealFile), ""))
        let next = action(tr("Show Next To-Do in Menu Bar", "メニューバーに次の 1 件も出す"), #selector(toggleShowNext), "")
        next.state = showNext ? .on : .off
        menu.addItem(next)
        let login = action(tr("Launch at Login", "ログイン時に起動"), #selector(toggleLogin), "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: tr("Quit TodoBar", "TodoBar を終了"),
                                action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        mi.isEnabled = false
        return mi
    }

    private func action(_ title: String, _ sel: Selector, _ key: String) -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        mi.target = self
        return mi
    }

    @objc private func finish(_ sender: NSMenuItem) { change(["done", String(sender.tag)]) }
    @objc private func reopen(_ sender: NSMenuItem) { change(["undo", String(sender.tag)]) }
    @objc private func moveToTop(_ sender: NSMenuItem) { change(["top", String(sender.tag)]) }
    @objc private func clearDone() { change(["clear"]) }

    @objc private func addTodo() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = tr("Add a To-Do", "ToDo を足す")
        let field = NSTextField(frame: NSRect(x: 0, y: 24, width: 320, height: 24))
        field.placeholderString = tr("What to do", "やること")
        let topBox = NSButton(checkboxWithTitle: tr("Make it the next one", "次にやるものにする"), target: nil, action: nil)
        topBox.frame = NSRect(x: 0, y: 0, width: 320, height: 20)
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 48))
        box.addSubview(field)
        box.addSubview(topBox)
        alert.accessoryView = box
        alert.addButton(withTitle: tr("Add", "足す"))
        alert.addButton(withTitle: tr("Cancel", "やめる"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        change(["add"] + (topBox.state == .on ? ["--top"] : []) + ["--", text])
    }

    @objc private func copyInstructions() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(claudeInstructions(cliPath: cliPath), forType: .string)
    }

    @objc private func revealFile() {
        guard let path = runCLI(cliPath, ["path"])?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        let url = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }

    @objc private func toggleShowNext() {
        UserDefaults.standard.set(!showNext, forKey: showNextKey)
        updateTitle()
    }

    @objc private func toggleLogin() {
        let svc = SMAppService.mainApp
        if svc.status == .enabled { try? svc.unregister() } else { try? svc.register() }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
