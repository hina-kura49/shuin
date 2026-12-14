// The launcher window (⌃⇧T), in the style of Raycast: an input at the top, the list below, and
// a bar of keys at the bottom. Everything works from the keyboard: j/k move, h/l jump between
// sections, x or Enter finishes, d sets the deadline, e edits, t moves to the top, ⌫ twice deletes,
// a or / types in the input (it filters, Enter adds, "@tomorrow 9:00" sets a deadline),
// Tab switches input ↔ list, ⌘K or : opens the command palette (everything else), Esc closes.
import AppKit
import SwiftUI

let doneShownLimit = 20

/// The state the panel shows. All changes to the list go through the CLI.
final class AppModel: ObservableObject {
    @Published var snapshot = Snapshot(bar: "☐", todos: [])
    @Published var failed = false
    @Published var lastError: String?
    @Published var options = BarOptions.load(.standard)
    @Published var linear: [LinearIssue] = []
    @Published var linearError: LinearError?
    @Published var linearLoading = false
    @Published var hasLinearKey = Linear.loadKey() != nil

    // keyboard
    @Published var selection: NavItem?
    @Published var focus: Focus = .list
    @Published var showDone = false
    @Published var showLinear = true
    @Published var draft = ""          // the text of the row being edited (text or deadline)
    @Published var newText = ""         // the input at the top: filters the list, Enter adds
    @Published var pendingDelete: Int?  // ⌫ once marks, ⌫ again deletes
    @Published var paletteOpen = false  // ⌘K or ":" — every action, by keyboard
    @Published var paletteIndex = 0
    var runCommand: (Command) -> Void = { _ in }

    var linearFetchedAt: Date?
    let cliPath: String
    var onChange: () -> Void = {}
    var close: () -> Void = {}

    init(cliPath: String) { self.cliPath = cliPath }

    /// The rows that match what is typed in the input.
    var visible: Snapshot {
        var s = snapshot
        s.todos = s.todos.filter { matchesQuery($0.text, newText) }
        return s
    }

    var visibleLinear: [LinearIssue] {
        linear.filter { matchesQuery($0.identifier + " " + $0.title, newText) }
    }

    var items: [NavItem] {
        navItems(visible, showDone: showDone || !newText.isEmpty, doneLimit: doneShownLimit,
                 linear: visibleLinear.map(\.identifier), showLinear: hasLinearKey && showLinear)
    }

    func refresh() {
        DispatchQueue.global(qos: .utility).async { [cliPath] in
            let r = runCLI(cliPath, ["json"])
            DispatchQueue.main.async {
                if r.ok, let snap = Snapshot.parse(r.out) {
                    self.failed = false
                    if snap != self.snapshot { self.setSnapshot(snap) }
                } else {
                    self.failed = true
                }
                self.onChange()
            }
        }
    }

    private func setSnapshot(_ snap: Snapshot) {
        let old = items
        snapshot = snap
        selection = reselected(selection, oldItems: old, newItems: items)
    }

    /// Run a change, show its error (for example a deadline the CLI could not read), then refresh.
    func change(_ args: [String], then: ((Bool) -> Void)? = nil) {
        DispatchQueue.global(qos: .userInitiated).async { [cliPath] in
            let r = runCLI(cliPath, args)
            DispatchQueue.main.async {
                self.lastError = r.ok ? nil : r.err.replacingOccurrences(of: "todobar: ", with: "")
                then?(r.ok)
                self.refresh()
            }
        }
    }

    func setOptions(_ o: BarOptions) {
        options = o
        o.save(.standard)
        onChange()
    }

    func refreshLinear(force: Bool = false) {
        guard let key = Linear.loadKey() else {
            hasLinearKey = false
            linear = []
            linearError = nil
            onChange()
            return
        }
        hasLinearKey = true
        if !force, let at = linearFetchedAt, Date().timeIntervalSince(at) < 60 { return }
        linearLoading = true
        let cycleOnly = UserDefaults.standard.bool(forKey: Linear.activeCycleOnlyKey)
        Linear.fetch(key: key, activeCycleOnly: cycleOnly) { result in
            DispatchQueue.main.async {
                self.linearLoading = false
                self.linearFetchedAt = Date()
                let old = self.items
                switch result {
                case .success(let issues): self.linear = issues; self.linearError = nil
                case .failure(let e): self.linearError = e
                }
                self.selection = reselected(self.selection, oldItems: old, newItems: self.items)
                self.onChange()
            }
        }
    }

    // MARK: actions shared by keys and clicks

    /// Called each time the panel opens: start in the list, on the first row.
    func opened() {
        focus = .list
        paletteOpen = false
        pendingDelete = nil
        lastError = nil
        if selection == nil || !items.contains(selection!) { selection = items.first }
    }

    func finish(_ id: Int) { change(["done", String(id)]) }
    func reopen(_ id: Int) { change(["undo", String(id)]) }
    func top(_ id: Int) { change(["top", String(id)]) }

    func startDue(_ id: Int) {
        selection = .todo(id)
        draft = snapshot.todos.first { $0.id == id }?.dueKey?.replacingOccurrences(of: "T", with: " ") ?? ""
        focus = .editDue(id)
    }

    func startEdit(_ id: Int) {
        selection = .todo(id)
        draft = snapshot.todos.first { $0.id == id }?.text ?? ""
        focus = .editText(id)
    }

    func submitDue(_ id: Int, _ when: String) {
        let w = when.trimmingCharacters(in: .whitespaces)
        change(["due", String(id), w.isEmpty ? "none" : w]) { ok in if ok { self.focus = .list } }
    }

    func submitEdit(_ id: Int) {
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { focus = .list; return }
        change(["edit", String(id), "--", t]) { ok in if ok { self.focus = .list } }
    }

    /// Add what is typed ("text @deadline"), then stay in the input for the next one.
    func add() {
        let (text, due) = splitDue(newText)
        guard !text.isEmpty else { return }
        var args = ["add"]
        if let due { args += ["--due", due] }
        change(args + ["--", text]) { ok in
            if ok { self.newText = ""; self.focus = .add }
        }
    }

    /// Typing filters the list; keep a matching row selected.
    func queryChanged() {
        let items = self.items
        if let sel = selection, items.contains(sel) { return }
        selection = items.first
    }

    func open(_ identifier: String) {
        guard let s = linear.first(where: { $0.identifier == identifier })?.url, let u = URL(string: s) else { return }
        NSWorkspace.shared.open(u)
    }

    // MARK: command palette

    func openPalette() {
        focus = .list
        paletteIndex = 0
        paletteOpen = true
    }

    func run(_ c: Command) {
        paletteOpen = false
        switch c {
        case .add: focus = .add
        case .toggleDone: showDone.toggle()
        case .refresh: refresh(); refreshLinear(force: true)
        default: runCommand(c)
        }
    }

    /// j/k or ↑/↓ move, Enter or a number runs, Esc closes.
    private func paletteKey(_ e: NSEvent) -> Bool {
        let all = Command.allCases
        switch e.keyCode {
        case KeyCode.escape: paletteOpen = false; return true
        case KeyCode.enter, KeyCode.space: run(all[paletteIndex]); return true
        case KeyCode.down: paletteIndex = min(paletteIndex + 1, all.count - 1); return true
        case KeyCode.up: paletteIndex = max(paletteIndex - 1, 0); return true
        default: break
        }
        let c = e.charactersIgnoringModifiers ?? ""
        if c == "j" || (e.modifierFlags.contains(.control) && c == "n") { paletteIndex = min(paletteIndex + 1, all.count - 1) }
        else if c == "k" || (e.modifierFlags.contains(.control) && c == "p") { paletteIndex = max(paletteIndex - 1, 0) }
        else if let n = Int(c), n >= 1, n <= all.count { run(all[n - 1]) }
        else if e.modifierFlags.contains(.command) && c == "k" { paletteOpen = false }
        return true
    }

    // MARK: keys

    /// Handle a key typed while the panel is open. Returns false to let a text field have it.
    func handleKey(_ e: NSEvent, typing: Bool) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .control, .option])
        if paletteOpen { return paletteKey(e) }
        if mods == [.command] && e.charactersIgnoringModifiers == "k" {
            openPalette(); return true
        }
        if e.keyCode == KeyCode.escape {
            if focus == .add && !newText.isEmpty {
                newText = ""
            } else if focus != .list || typing {
                focus = .list
                NSApp.keyWindow?.makeFirstResponder(nil)
                focus = .list
            } else if pendingDelete != nil {
                pendingDelete = nil
            } else {
                close()
            }
            return true
        }
        if e.keyCode == KeyCode.tab && mods.isEmpty {
            focus = focus.tabbed(back: e.modifierFlags.contains(.shift))
            return true
        }
        if focus == .add {
            let ctrl = mods == [.control]
            if e.keyCode == KeyCode.down || (ctrl && e.charactersIgnoringModifiers == "j") {
                selection = moved(selection, in: items, by: 1); return true
            }
            if e.keyCode == KeyCode.up || (ctrl && e.charactersIgnoringModifiers == "k") {
                selection = moved(selection, in: items, by: -1); return true
            }
        }
        // Enter, typing and ⌘-shortcuts belong to the text field (Enter submits there)
        guard focus == .list, !typing, mods.isEmpty else { return false }
        guard let key = listKey(chars: e.characters ?? "", keyCode: e.keyCode) else { return true }
        if key != .delete { pendingDelete = nil }
        let items = self.items
        switch key {
        case .down: selection = moved(selection, in: items, by: 1)
        case .up: selection = moved(selection, in: items, by: -1)
        case .nextSection: selection = jumpedSection(selection, in: items, dir: 1)
        case .prevSection: selection = jumpedSection(selection, in: items, dir: -1)
        case .first: selection = items.first
        case .last: selection = items.last
        case .add: focus = .add
        case .search: focus = .add
        case .palette: openPalette()
        case .refresh: refresh(); refreshLinear(force: true)
        case .toggleDone:
            showDone.toggle()
            if showDone, let first = items.first(where: { $0.section == 1 }) ?? self.items.first(where: { $0.section == 1 }) {
                selection = first
            } else if case .done = selection {
                selection = self.items.first
            }
        case .activate:
            switch selection {
            case .todo(let id): finish(id)
            case .done(let id): reopen(id)
            case .linear(let ident): open(ident)
            case nil: selection = items.first
            }
        case .dueDate: if case .todo(let id) = selection { startDue(id) }
        case .edit: if case .todo(let id) = selection { startEdit(id) }
        case .top: if case .todo(let id) = selection { top(id) }
        case .delete:
            let id: Int
            switch selection {
            case .todo(let i), .done(let i): id = i
            default: return true
            }
            if pendingDelete == id {
                pendingDelete = nil
                change(["rm", String(id)])
            } else {
                pendingDelete = id
            }
        }
        return true
    }
}


// MARK: - Look
// Monochrome restraint in the manner of Linear: one quiet surface (blue-tinted near-black in dark mode),
// hairlines, greys, and one accent (#5E6AD2) only where something needs you: overdue, the selected row,
// done, a deadline being typed.

enum Look {
    static let width: CGFloat = 880    // a little larger than Raycast (750 × 475)
    static let height: CGFloat = 560
    static let radius: CGFloat = 12
    static let rowRadius: CGFloat = 6
    static let accent = Color(red: 0x5E / 255, green: 0x6A / 255, blue: 0xD2 / 255)
    static let surface = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0x16 / 255, green: 0x17 / 255, blue: 0x1C / 255, alpha: 1)
            : NSColor(srgbRed: 0xFC / 255, green: 0xFC / 255, blue: 0xFD / 255, alpha: 1)
    })
    static let selected = Color.primary.opacity(0.07)
    static let hover = Color.primary.opacity(0.035)
    static let hairline = Color.primary.opacity(0.08)
    static let faint = Color.secondary.opacity(0.75)
}

struct PanelView: View {
    @ObservedObject var model: AppModel
    var actions: PanelActions
    @FocusState private var field: Focus?

    var body: some View {
        VStack(spacing: 0) {
            input
            Rectangle().fill(Look.hairline).frame(height: 1)
            if model.paletteOpen {
                palette.frame(maxHeight: .infinity, alignment: .top)
            } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        content
                    }
                    .padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 10)
                }
                .onChange(of: model.selection) { sel in
                    if let sel { proxy.scrollTo(sel) }
                }
            }
            .frame(maxHeight: .infinity)
            }
            Rectangle().fill(Look.hairline).frame(height: 1)
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)  // fill the window, title bar area included
        .background(Look.surface)
        .ignoresSafeArea()
        .tint(Look.accent)
        // keep the model's focus and SwiftUI's in step
        .onChange(of: model.focus) { f in
            let want: Focus? = f == .list ? nil : f
            if field != want { field = want }
            if f == .list { DispatchQueue.main.async { NSApp.keyWindow?.makeFirstResponder(nil) } }
        }
        .onChange(of: field) { f in
            if let f, model.focus != f { model.focus = f }
        }
        .onChange(of: model.newText) { _ in model.queryChanged() }
    }

    // MARK: input

    private var input: some View {
        HStack(spacing: 10) {
            TextField(tr("Add or search…", "書く・探す…"), text: $model.newText)
                .textFieldStyle(.plain)
                .font(.system(size: 17))
                .focused($field, equals: .add)
                .onSubmit(model.add)
            if let due = splitDue(model.newText).due {
                Text(due).font(.system(size: 12, weight: .medium)).foregroundColor(Look.accent)
            } else if model.focus == .add {
                Text(tr("@ for a deadline", "@ で期限")).font(.system(size: 12)).foregroundColor(Look.faint)
            }
        }
        .padding(.horizontal, 20)
        .frame(height: 54)
    }

    // MARK: palette

    private var palette: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(tr("Commands", "コマンド")).font(.system(size: 10.5, weight: .semibold)).foregroundColor(Look.faint)
                .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 6)
            ForEach(Array(Command.allCases.enumerated()), id: \.offset) { i, c in
                HStack(spacing: 12) {
                    Text("\(i + 1)").font(.system(size: 11.5).monospacedDigit()).foregroundColor(Look.faint).frame(width: 16)
                    Text(c.title).font(.system(size: 14))
                    Spacer()
                    if let k = c.key { keycap(k) }
                }
                .frame(height: 36)
                .modifier(RowBackground(selected: i == model.paletteIndex, hover: false))
                .padding(.horizontal, 10)
                .onTapGesture { model.run(c) }
            }
        }
    }

    // MARK: list

    @ViewBuilder private var content: some View {
        let s = model.visible
        if model.failed {
            note(tr("Could not read the list: ", "一覧を読めませんでした: ") + model.cliPath, color: .red)
        }
        if let e = model.lastError { note(e, color: .red) }

        sectionTitle(tr("To do", "ToDo"))
        if s.open.isEmpty {
            note(model.newText.isEmpty ? tr("Nothing to do.", "やることはありません。")
                                       : tr("↵ to add “\(splitDue(model.newText).text)”", "↵ で「\(splitDue(model.newText).text)」を足す"))
        }
        ForEach(s.open) { t in
            TodoRow(todo: t, model: model, field: $field).id(NavItem.todo(t.id))
        }

        let done = s.recentlyDone(limit: doneShownLimit)
        if !done.isEmpty {
            let open = model.showDone || !model.newText.isEmpty
            sectionTitle(tr("Done", "終えたもの"), count: done.count, collapsed: !open) { model.showDone.toggle() }
            if open {
                ForEach(done) { t in DoneRow(todo: t, model: model).id(NavItem.done(t.id)) }
            }
        }

        if model.hasLinearKey {
            let issues = model.visibleLinear
            sectionTitle("Linear", count: issues.count, collapsed: !model.showLinear) { model.showLinear.toggle() }
            if model.showLinear {
                if let e = model.linearError { note(e.message) }
                ForEach(issues) { issue in
                    LinearRow(issue: issue, selected: model.selection == .linear(issue.identifier)) {
                        model.selection = .linear(issue.identifier)
                        model.open(issue.identifier)
                    }
                    .id(NavItem.linear(issue.identifier))
                }
                if issues.isEmpty && model.linearError == nil && !model.linearLoading {
                    note(tr("No open issues assigned to you.", "担当の課題はありません。"))
                }
            }
        }
    }

    private func sectionTitle(_ title: String, count: Int? = nil, collapsed: Bool? = nil,
                              toggle: (() -> Void)? = nil) -> some View {
        HStack(spacing: 6) {
            Text(lang == .en ? title.uppercased() : title).font(.system(size: 10.5, weight: .semibold)).tracking(0.6)
            if let count, collapsed == true { Text("\(count)").font(.system(size: 10.5)) }
            Spacer()
        }
        .foregroundColor(Look.faint)
        .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 6)
        .contentShape(Rectangle())
        .onTapGesture { toggle?() }
    }

    private func note(_ s: String, color: Color = Look.faint) -> some View {
        Text(s).font(.system(size: 13)).foregroundColor(color)
            .padding(.horizontal, 10).padding(.vertical, 8)
    }

    // MARK: footer

    private var footer: some View {
        HStack(spacing: 16) {
            summary
            Spacer()
            ForEach(hints, id: \.0) { h in
                HStack(spacing: 5) {
                    keycap(h.0)
                    Text(h.1).foregroundColor(Look.faint)
                }
            }
            settingsMenu
        }
        .font(.system(size: 11.5))
        .padding(.horizontal, 16)
        .frame(height: 36)
    }

    private var summary: some View {
        let s = model.snapshot
        return HStack(spacing: 0) {
            Text(tr("\(s.open.count) open", "残り \(s.open.count)")).foregroundColor(Look.faint)
            if s.overdue > 0 {
                Text(" · ").foregroundColor(Look.faint)
                Text(tr("\(s.overdue) overdue", "期限切れ \(s.overdue)")).fontWeight(.semibold).foregroundColor(Look.accent)
            }
        }
    }

    /// Only the few keys that matter for where you are.
    private var hints: [(String, String)] {
        if model.paletteOpen { return [("↵", tr("Run", "実行")), ("esc", tr("Back", "戻る"))] }
        if model.focus == .add { return [("↵", tr("Add", "足す")), ("⇥", tr("List", "一覧"))] }
        switch model.selection {
        case .todo: return [("x", tr("Done", "完了")), ("d", tr("Due", "期限")), ("a", tr("Add", "足す")), ("⌘K", tr("Commands", "コマンド"))]
        case .done: return [("x", tr("Undo", "戻す")), ("a", tr("Add", "足す"))]
        case .linear: return [("↵", tr("Open", "開く")), ("a", tr("Add", "足す"))]
        case nil: return [("a", tr("Add", "足す")), ("⌘K", tr("Commands", "コマンド"))]
        }
    }

    private var settingsMenu: some View {
        Menu {
            Toggle(tr("Show in Menu Bar", "メニューバーにも出す"), isOn: Binding(get: actions.menuBarShown, set: { _ in actions.toggleMenuBar() }))
            if actions.menuBarShown() {
                Section(tr("Menu bar shows", "メニューバーに出すもの")) {
                    optionToggle(tr("Overdue count (!)", "期限切れの数（!）"), \.showOverdue)
                    optionToggle(tr("Due today count (⏰)", "今日が期限の数（⏰）"), \.showToday)
                    optionToggle(tr("Next to-do", "次の 1 件"), \.showNext)
                    optionToggle(tr("Linear issue count (L)", "Linear の課題の数（L）"), \.showLinear)
                }
            }
            Divider()
            Button(model.hasLinearKey ? tr("Linear Settings…", "Linear の設定…") : tr("Connect Linear…", "Linear をつなぐ…"),
                   action: actions.linearSettings)
            Button(tr("Copy Instructions for Claude Code", "Claude Code 向けの指示をコピー"), action: actions.copyInstructions)
            Button(tr("Show List File in Finder", "一覧のファイルを Finder で見る"), action: actions.revealFile)
            Toggle(tr("Launch at Login", "ログイン時に起動"), isOn: Binding(get: actions.loginEnabled, set: { _ in actions.toggleLogin() }))
            Section(tr("Keys", "キー")) {
                Text(tr("j k move · h l section · x done · d due · e edit · t top · ⌫⌫ delete · / search · v done list · esc close",
                        "j k 移動・h l 区切り・x 完了・d 期限・e 書き直す・t 一番上・⌫⌫ 消す・/ 探す・v 終えたもの・esc 閉じる"))
            }
            Divider()
            Button(tr("Quit TodoBar", "TodoBar を終了"), action: { NSApp.terminate(nil) })
        } label: {
            Image(systemName: "ellipsis").foregroundColor(Look.faint)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private func optionToggle(_ title: String, _ path: WritableKeyPath<BarOptions, Bool>) -> some View {
        Toggle(title, isOn: Binding(get: { model.options[keyPath: path] }, set: {
            var o = model.options
            o[keyPath: path] = $0
            model.setOptions(o)
        }))
    }
}

// MARK: - Small parts

func keycap(_ k: String) -> some View {
    Text(k)
        .font(.system(size: 10.5, weight: .medium))
        .foregroundColor(.secondary)
        .padding(.horizontal, 4).frame(minWidth: 17, minHeight: 16)
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.primary.opacity(0.14), lineWidth: 1))
}

func dueText(_ due: Due) -> String {
    due.label(today: Calendar.current.dateComponents([.year, .month, .day], from: Date()))
}

/// The row look shared by every list: a soft tint when selected, fainter on hover.
struct RowBackground: ViewModifier {
    let selected: Bool
    let hover: Bool

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10)
            .background(RoundedRectangle(cornerRadius: Look.rowRadius).fill(selected ? Look.selected : hover ? Look.hover : .clear))
            .overlay(alignment: .leading) {
                if selected { Capsule().fill(Look.accent).frame(width: 2.5).padding(.vertical, 9) }
            }
            .contentShape(Rectangle())
    }
}

/// What the window asks the app to do (things that need AppKit windows or the login item).
struct PanelActions {
    var linearSettings: () -> Void
    var copyInstructions: () -> Void
    var revealFile: () -> Void
    var loginEnabled: () -> Bool
    var toggleLogin: () -> Void
    var menuBarShown: () -> Bool
    var toggleMenuBar: () -> Void
}

struct TodoRow: View {
    let todo: Todo
    @ObservedObject var model: AppModel
    var field: FocusState<Focus?>.Binding
    @State private var hover = false

    private var selected: Bool { model.selection == .todo(todo.id) }
    private var editingDue: Bool { model.focus == .editDue(todo.id) }
    private var editingText: Bool { model.focus == .editText(todo.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Button { model.finish(todo.id) } label: {
                    Circle().strokeBorder(circleColor, lineWidth: 1.3).frame(width: 14, height: 14)
                }
                .buttonStyle(.plain)
                .help(tr("Finish (x)", "完了（x）"))
                if editingText {
                    TextField("", text: $model.draft)
                        .textFieldStyle(.plain).font(.system(size: 13.5))
                        .focused(field, equals: .editText(todo.id))
                        .onSubmit { model.submitEdit(todo.id) }
                } else {
                    Text(todo.text).font(.system(size: 13.5)).lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 12)
                if model.pendingDelete == todo.id {
                    Text(tr("⌫ again to delete", "もう一度 ⌫ で消す")).font(.system(size: 11.5)).foregroundColor(.red)
                } else if let due = todo.due {
                    Text(dueText(due)).font(.system(size: 11.5, weight: dueWeight).monospacedDigit()).foregroundColor(dueColor)
                        .onTapGesture { model.startDue(todo.id) }
                }
            }
            .frame(height: 34)
            if editingDue { dueEditor.padding(.leading, 26).padding(.bottom, 8) }
        }
        .modifier(RowBackground(selected: selected, hover: hover))
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { model.startEdit(todo.id) }
        .onTapGesture { model.selection = .todo(todo.id) }
        .contextMenu {
            Button(tr("Set Deadline…  d", "期限…  d")) { model.startDue(todo.id) }
            Button(tr("Edit  e", "書き直す  e")) { model.startEdit(todo.id) }
            Button(tr("Move to Top  t", "一番上へ  t")) { model.top(todo.id) }
            Divider()
            Button(tr("Delete", "消す")) { model.change(["rm", String(todo.id)]) }
        }
    }

    private var circleColor: Color {
        todo.dueState == .overdue ? Look.accent : Color.secondary.opacity(selected ? 0.8 : 0.45)
    }

    private var dueColor: Color {
        switch todo.dueState {
        case .overdue: return Look.accent
        case .today: return .primary
        default: return Look.faint
        }
    }

    private var dueWeight: Font.Weight { todo.dueState == .overdue ? .semibold : .regular }

    /// Lives in the row, so it stays open until Enter, Esc or a choice.
    private var dueEditor: some View {
        HStack(spacing: 14) {
            TextField(tr("12/20 15:00, tomorrow, fri", "12/20 15:00、明日 9時、金曜"), text: $model.draft)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .padding(.horizontal, 8).frame(width: 200, height: 24)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Look.accent, lineWidth: 1))
                .focused(field, equals: .editDue(todo.id))
                .onSubmit { model.submitDue(todo.id, model.draft) }
            ForEach([(tr("Today", "今日"), "today"), (tr("Tomorrow", "明日"), "tomorrow"), ("+3d", "+3d"), ("+1w", "+1w"),
                     (tr("None", "なし"), "none")], id: \.1) { item in
                Button(item.0) { model.submitDue(todo.id, item.1) }
                    .buttonStyle(.plain).font(.system(size: 12)).foregroundColor(.primary)
            }
            Spacer()
        }
    }
}

struct DoneRow: View {
    let todo: Todo
    @ObservedObject var model: AppModel
    @State private var hover = false

    var body: some View {
        HStack(spacing: 12) {
            Button { model.reopen(todo.id) } label: {
                ZStack {
                    Circle().fill(Look.accent).frame(width: 14, height: 14)
                    Image(systemName: "checkmark").font(.system(size: 7.5, weight: .bold))
                        .foregroundColor(.white)
                }
            }
            .buttonStyle(.plain)
            .help(tr("Bring back (x)", "戻す（x）"))
            Text(todo.text).font(.system(size: 13.5)).strikethrough(color: Look.faint).foregroundColor(Look.faint).lineLimit(1)
            Spacer()
            if model.pendingDelete == todo.id {
                Text(tr("⌫ again to delete", "もう一度 ⌫ で消す")).font(.system(size: 11.5)).foregroundColor(.red)
            }
        }
        .frame(height: 32)
        .modifier(RowBackground(selected: model.selection == .done(todo.id), hover: hover))
        .onHover { hover = $0 }
        .onTapGesture { model.selection = .done(todo.id) }
    }
}

struct LinearRow: View {
    let issue: LinearIssue
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 12) {
            Text(issue.identifier).font(.system(size: 11.5, design: .monospaced)).foregroundColor(Look.faint)
                .frame(width: 70, alignment: .leading)
            Text(issue.title).font(.system(size: 13.5)).lineLimit(1)
            Spacer(minLength: 12)
            if let d = issue.dueDate, let due = Due(d) {
                Text(dueText(due)).font(.system(size: 11.5)).foregroundColor(Look.faint)
            }
            Text(issue.stateName).font(.system(size: 11.5))
                .foregroundColor(issue.stateType == "started" ? .primary : Look.faint)
        }
        .frame(height: 34)
        .modifier(RowBackground(selected: selected, hover: hover))
        .onHover { hover = $0 }
        .onTapGesture(perform: action)
        .help(tr("Open in Linear (↵)", "Linear で開く（↵）"))
    }
}
