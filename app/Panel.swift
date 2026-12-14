// The launcher window: an input at the top, a board below (To do · In progress · Done · Linear),
// and a bar of keys at the bottom. Everything works from the keyboard: h/j/k/l move between cards,
// H/L move the card to the next column, x or Enter finishes, d sets the deadline, e edits, t moves to
// the top, Space grabs a card (then h/j/k/l carry it), ⌫ twice deletes, a adds ("@tomorrow 9:00" sets a
// deadline), f finds, Tab switches input ↔ board, ⌘K or : opens the command palette, Esc closes.
import AppKit
import SwiftUI

let doneShownLimit = 30

/// The state the window shows. All changes to the list go through the CLI.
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
    @Published var draft = ""          // the text of the card being edited (text or deadline)
    @Published var newText = ""         // the input at the top: filters the board, Enter adds
    @Published var finding = false      // f: the input only searches (Enter goes back to the board)
    @Published var pendingDelete: Int?  // ⌫ once marks, ⌫ again deletes
    @Published var paletteOpen = false  // ⌘K or ":" — every other action, by keyboard
    @Published var paletteIndex = 0
    /// Space grabs the selected card; while grabbed, h/j/k/l move the card instead of the selection.
    @Published var grab = Grab()
    var grabbing: Bool { grab.active }
    /// After moving a card, keep it selected in its new column once the list comes back.
    private var follow: NavItem?
    var runCommand: (Command) -> Void = { _ in }

    var linearFetchedAt: Date?
    let cliPath: String
    var onChange: () -> Void = {}
    var close: () -> Void = {}

    init(cliPath: String) { self.cliPath = cliPath }

    /// The cards that match what is typed in the input.
    var visible: Snapshot {
        var s = snapshot
        s.todos = s.todos.filter { matchesQuery($0.text, newText) }
        return s
    }

    var visibleLinear: [LinearIssue] {
        linear.filter { matchesQuery($0.identifier + " " + $0.title, newText) }
    }

    var columns: [[NavItem]] {
        boardColumns(visible, doneLimit: doneShownLimit, linear: hasLinearKey ? visibleLinear.map(\.identifier) : [])
    }

    func todo(_ id: Int) -> Todo? { snapshot.todos.first { $0.id == id } }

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
        let old = columns
        // cards slide to their new places
        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) { snapshot = snap }
        if let f = follow, gridPosition(f, in: columns) != nil {
            selection = f
            follow = nil
        } else {
            selection = gridReselected(selection, old: old, new: columns)
        }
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
                let old = self.columns
                switch result {
                case .success(let issues): self.linear = issues; self.linearError = nil
                case .failure(let e): self.linearError = e
                }
                self.selection = gridReselected(self.selection, old: old, new: self.columns)
                self.onChange()
            }
        }
    }

    // MARK: actions shared by keys and clicks

    /// Called each time the window opens: start on the board, on a card.
    func opened() {
        focus = .list
        paletteOpen = false
        pendingDelete = nil
        lastError = nil
        if gridPosition(selection, in: columns) == nil { selection = gridMoved(nil, in: columns, dx: 0, dy: 0) }
    }

    func finish(_ id: Int) { follow = .done(id); change(["done", String(id)]) }
    func top(_ id: Int) { change(["top", String(id)]) }

    /// H / L: move the selected card one column.
    func moveCard(dir: Int) {
        guard let (c, _) = gridPosition(selection, in: columns), let col = BoardColumn(rawValue: c) else { return }
        let id: Int
        switch selection {
        case .todo(let i), .done(let i): id = i
        default: return
        }
        guard let args = moveCardCommand(from: col, dir: dir, id: id) else { return }
        follow = args[0] == "done" ? .done(id) : .todo(id)
        change(args)
    }

    /// Shift+J / Shift+K: move the grabbed card down / up in its column.
    func moveCardVertically(dir: Int) {
        guard let (id, other) = swapNeighbor(selection, in: columns, dir: dir) else { return }
        follow = .todo(id)
        change(["swap", String(id), String(other)])
    }

    func startDue(_ id: Int) {
        selection = .todo(id)
        draft = todo(id)?.dueKey?.replacingOccurrences(of: "T", with: " ") ?? ""
        focus = .editDue(id)
    }

    func startEdit(_ id: Int) {
        selection = .todo(id)
        draft = todo(id)?.text ?? ""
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

    /// Enter in the input: add the to-do, or (after f) go back to the board on the first match.
    func submitInput() {
        if finding {
            focus = .list
            selection = gridMoved(nil, in: columns, dx: 0, dy: 0)
        } else {
            add()
        }
    }

    /// Typing filters the board; keep a matching card selected.
    func queryChanged() {
        if gridPosition(selection, in: columns) == nil { selection = gridMoved(nil, in: columns, dx: 0, dy: 0) }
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
        case .add: finding = false; focus = .add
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

    /// Letting go of Space drops a card that was carried while holding it.
    func handleKeyUp(_ e: NSEvent) {
        if e.keyCode == KeyCode.space { grab.spaceUp() }
    }

    /// Handle a key typed while the window is open. Returns false to let a text field have it.
    /// Whether a text field is in use is decided by `focus` (the model), not by AppKit's first
    /// responder, so h/j/k/l never end up typed into the input by accident.
    func handleKey(_ e: NSEvent, typing: Bool) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .control, .option])
        if paletteOpen { return paletteKey(e) }
        if mods == [.command] && e.charactersIgnoringModifiers == "k" {
            openPalette(); return true
        }
        if e.keyCode == KeyCode.escape {
            if grab.active {
                grab.drop()
            } else if focus == .add && !newText.isEmpty {
                newText = ""
            } else if focus != .list {
                focus = .list
            } else if pendingDelete != nil {
                pendingDelete = nil
            } else if !newText.isEmpty {
                newText = ""          // clear the search
                finding = false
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
                selection = gridMoved(selection, in: columns, dx: 0, dy: 1); return true
            }
            if e.keyCode == KeyCode.up || (ctrl && e.charactersIgnoringModifiers == "k") {
                selection = gridMoved(selection, in: columns, dx: 0, dy: -1); return true
            }
        }
        // In a text field: typing, Enter (submits there) and ⌘-shortcuts belong to it
        if focus != .list { return false }
        guard mods.isEmpty else { return false }
        if typing { NSApp.keyWindow?.makeFirstResponder(nil) }  // a stray focused field must not eat h/j/k/l
        if e.keyCode == KeyCode.space {
            if !e.isARepeat {
                let canGrab: Bool
                if case .todo = selection { canGrab = true } else { canGrab = false }
                grab.spaceDown(canGrab: canGrab)
            }
            return true
        }
        if grab.active {
            switch listKey(chars: e.characters ?? "", keyCode: e.keyCode) {
            case .left, .moveLeft: moveCard(dir: -1); grab.didMove()
            case .right, .moveRight: moveCard(dir: 1); grab.didMove()
            case .down, .moveDown: moveCardVertically(dir: 1); grab.didMove()
            case .up, .moveUp: moveCardVertically(dir: -1); grab.didMove()
            case .activate: grab.drop()
            default: break
            }
            return true
        }
        guard let key = listKey(chars: e.characters ?? "", keyCode: e.keyCode) else { return true }
        if key != .delete { pendingDelete = nil }
        let cols = columns
        switch key {
        case .down: selection = gridMoved(selection, in: cols, dx: 0, dy: 1)
        case .up: selection = gridMoved(selection, in: cols, dx: 0, dy: -1)
        case .left: selection = gridMoved(selection, in: cols, dx: -1, dy: 0)
        case .right: selection = gridMoved(selection, in: cols, dx: 1, dy: 0)
        case .first: selection = gridMoved(selection, in: cols, dx: 0, dy: -10_000)
        case .last: selection = gridMoved(selection, in: cols, dx: 0, dy: 10_000)
        case .moveLeft: moveCard(dir: -1)
        case .moveRight: moveCard(dir: 1)
        case .moveDown: moveCardVertically(dir: 1)
        case .moveUp: moveCardVertically(dir: -1)
        case .add: finding = false; focus = .add
        case .find: finding = true; focus = .add
        case .palette: openPalette()
        case .refresh: refresh(); refreshLinear(force: true)
        case .activate:
            switch selection {
            case .todo(let id): finish(id)
            case .done(let id): follow = .todo(id); change(["undo", String(id)])
            case .linear(let ident): open(ident)
            case nil: selection = gridMoved(nil, in: cols, dx: 0, dy: 0)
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
// hairlines, greys, and one accent (#5E6AD2) only where something needs you: overdue, the selected card,
// done, a deadline being typed.

enum Look {
    static let width: CGFloat = 1040   // a board needs room: four columns
    static let height: CGFloat = 620
    static let radius: CGFloat = 12
    static let cardRadius: CGFloat = 8
    static let accent = Color(red: 0x5E / 255, green: 0x6A / 255, blue: 0xD2 / 255)
    static let surface = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0x16 / 255, green: 0x17 / 255, blue: 0x1C / 255, alpha: 1)
            : NSColor(srgbRed: 0xF7 / 255, green: 0xF7 / 255, blue: 0xF8 / 255, alpha: 1)
    })
    static let card = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0x1F / 255, green: 0x20 / 255, blue: 0x26 / 255, alpha: 1)
            : NSColor.white
    })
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
                board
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
            // Only takes keys after a or / (or a click), so h/j/k/l always move on the board
            Image(systemName: model.finding ? "magnifyingglass" : "plus")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(model.focus == .add ? .primary : Look.faint)
                .frame(width: 16)
            TextField(model.finding ? tr("Find…", "探す…") : tr("Add a to-do…  (a)   Find  (f)", "足す…（a）　探す（f）"),
                      text: $model.newText)
                .textFieldStyle(.plain)
                .font(.system(size: 17))
                .focused($field, equals: .add)
                .disabled(model.focus != .add)
                .onSubmit(model.submitInput)
            if model.finding {
                if !model.newText.isEmpty {
                    Text(tr("\(model.columns.reduce(0) { $0 + $1.count }) found", "\(model.columns.reduce(0) { $0 + $1.count }) 件"))
                        .font(.system(size: 12)).foregroundColor(Look.faint)
                }
            } else if let due = splitDue(model.newText).due {
                Text(due).font(.system(size: 12, weight: .medium)).foregroundColor(Look.accent)
            } else if model.focus == .add {
                Text(tr("@ for a deadline", "@ で期限")).font(.system(size: 12)).foregroundColor(Look.faint)
            }
        }
        .padding(.horizontal, 20)
        .frame(height: 54)
        .contentShape(Rectangle())
        .onTapGesture { model.finding = false; model.focus = .add }
    }

    // MARK: board

    private var board: some View {
        let cols = model.columns
        let shown: [BoardColumn] = model.hasLinearKey ? BoardColumn.allCases : [.todo, .doing, .done]
        return VStack(alignment: .leading, spacing: 0) {
            if model.failed {
                note(tr("Could not read the list: ", "一覧を読めませんでした: ") + model.cliPath, color: .red)
            }
            if let e = model.lastError { note(e, color: .red) }
            HStack(alignment: .top, spacing: 4) {
                ForEach(shown, id: \.self) { c in
                    column(c, cols[c.rawValue])
                }
            }
            .padding(.horizontal, 6).padding(.top, 12)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func column(_ c: BoardColumn, _ items: [NavItem]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                statusIcon(c)
                Text(c.title).font(.system(size: 12.5, weight: .medium))
                Text("\(items.count)").font(.system(size: 12)).foregroundColor(Look.faint)
                Spacer()
                if c == .linear && model.linearLoading { ProgressView().controlSize(.mini) }
            }
            .padding(.horizontal, 12).padding(.bottom, 6)
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 8) {
                        if c == .linear, let e = model.linearError { note(e.message) }
                        if items.isEmpty { emptyNote(c) }
                        ForEach(items, id: \.self) { item in card(item).id(item) }
                    }
                    .padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 16)  // room for a lifted card
                }
                .onChange(of: model.selection) { sel in
                    if let sel, items.contains(sel) { proxy.scrollTo(sel) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private func card(_ item: NavItem) -> some View {
        switch item {
        case .todo(let id), .done(let id):
            if let t = model.todo(id) { TodoCard(todo: t, model: model, field: $field) }
        case .linear(let ident):
            if let issue = model.linear.first(where: { $0.identifier == ident }) {
                LinearCard(issue: issue, selected: model.selection == item) {
                    model.selection = item
                    model.open(ident)
                }
            }
        }
    }

    /// Linear-like status marks, drawn in greys; only "done" takes the accent.
    @ViewBuilder private func statusIcon(_ c: BoardColumn) -> some View {
        switch c {
        case .todo: Circle().strokeBorder(Look.faint, lineWidth: 1.4).frame(width: 13, height: 13)
        case .doing:
            ZStack {
                Circle().strokeBorder(Color.primary.opacity(0.7), lineWidth: 1.4)
                HalfCircle().fill(Color.primary.opacity(0.7)).padding(3)
            }
            .frame(width: 13, height: 13)
        case .done:
            ZStack {
                Circle().fill(Look.accent)
                Image(systemName: "checkmark").font(.system(size: 7, weight: .bold)).foregroundColor(.white)
            }
            .frame(width: 13, height: 13)
        case .linear: Image(systemName: "square.stack").font(.system(size: 11)).foregroundColor(Look.faint)
        }
    }

    private func emptyNote(_ c: BoardColumn) -> some View {
        let s: String
        switch c {
        case .todo: s = model.newText.isEmpty ? tr("Nothing to do.", "やることはありません。")
                                              : tr("↵ adds “\(splitDue(model.newText).text)”", "↵ で「\(splitDue(model.newText).text)」を足す")
        case .doing: s = tr("L moves a card here.", "L でここへ移せます。")
        case .done: s = tr("Nothing yet.", "まだありません。")
        case .linear: s = tr("No open issues.", "担当の課題はありません。")
        }
        return Text(s).font(.system(size: 12)).foregroundColor(Look.faint)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .overlay(RoundedRectangle(cornerRadius: Look.cardRadius).strokeBorder(Look.hairline, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
    }

    private func note(_ s: String, color: Color = Look.faint) -> some View {
        Text(s).font(.system(size: 12.5)).foregroundColor(color)
            .padding(.horizontal, 6).padding(.vertical, 6)
    }

    // MARK: palette

    private var palette: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(tr("Commands", "コマンド")).font(.system(size: 10.5, weight: .semibold)).foregroundColor(Look.faint)
                .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 6)
            ForEach(Array(Command.allCases.enumerated()), id: \.offset) { i, c in
                HStack(spacing: 12) {
                    Text("\(i + 1)").font(.system(size: 11.5).monospacedDigit()).foregroundColor(Look.faint).frame(width: 16)
                    Text(c.title).font(.system(size: 14))
                    Spacer()
                    if let k = c.key { keycap(k) }
                }
                .padding(.horizontal, 10)
                .frame(height: 36)
                .background(RoundedRectangle(cornerRadius: 6).fill(i == model.paletteIndex ? Color.primary.opacity(0.07) : .clear))
                .overlay(alignment: .leading) {
                    if i == model.paletteIndex { Capsule().fill(Look.accent).frame(width: 2.5).padding(.vertical, 9) }
                }
                .contentShape(Rectangle())
                .padding(.horizontal, 10)
                .onTapGesture { model.run(c) }
            }
        }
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
        if model.grabbing {
            return [("hjkl", tr("Move the card", "カードを動かす")), ("space", tr("Drop", "置く"))]
        }
        if model.focus == .add && model.finding {
            return [("↵", tr("To the board", "ボードへ")), ("esc", tr("Clear", "やめる"))]
        }
        if model.focus == .add { return [("↵", tr("Add", "足す")), ("⇥", tr("Board", "ボードへ")), ("esc", tr("Leave", "抜ける"))] }
        switch model.selection {
        case .todo: return [("hjkl", tr("Move", "移動")), ("space", tr("Grab", "つかむ")), ("x", tr("Done", "完了")),
                            ("d", tr("Due", "期限")), ("a", tr("Add", "足す")), ("f", tr("Find", "探す")), ("⌘K", tr("Commands", "コマンド"))]
        case .done: return [("hjkl", tr("Move", "移動")), ("x", tr("Undo", "戻す")), ("⌘K", tr("Commands", "コマンド"))]
        case .linear: return [("hjkl", tr("Move", "移動")), ("↵", tr("Open", "開く")), ("⌘K", tr("Commands", "コマンド"))]
        case nil: return [("a", tr("Add", "足す")), ("⌘K", tr("Commands", "コマンド"))]
        }
    }
}

// MARK: - Small parts

struct HalfCircle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.minY))
        p.addArc(center: CGPoint(x: r.midX, y: r.midY), radius: r.width / 2, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
        p.closeSubpath()
        return p
    }
}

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

/// The card look: a raised surface, a hairline border, the accent border when selected.
struct CardBackground: ViewModifier {
    let selected: Bool
    let hover: Bool

    func body(content: Content) -> some View {
        content
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Look.cardRadius).fill(Look.card))
            .overlay(RoundedRectangle(cornerRadius: Look.cardRadius)
                .strokeBorder(selected ? Look.accent : Color.primary.opacity(hover ? 0.16 : 0.08), lineWidth: selected ? 1.5 : 1))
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

struct TodoCard: View {
    let todo: Todo
    @ObservedObject var model: AppModel
    var field: FocusState<Focus?>.Binding
    @State private var hover = false

    private var item: NavItem { todo.done ? .done(todo.id) : .todo(todo.id) }
    private var selected: Bool { model.selection == item }
    private var grabbed: Bool { selected && model.grabbing && !todo.done && model.focus == .list }
    private var editingDue: Bool { model.focus == .editDue(todo.id) }
    private var editingText: Bool { model.focus == .editText(todo.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Text("#\(todo.id)").font(.system(size: 11, design: .monospaced)).foregroundColor(Look.faint)
                Spacer()
                if let src = todo.source { Text(src).font(.system(size: 11)).foregroundColor(Look.faint) }
            }
            if editingText {
                TextField("", text: $model.draft, axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 13.5)).lineLimit(1...4)
                    .focused(field, equals: .editText(todo.id))
                    .onSubmit { model.submitEdit(todo.id) }
            } else {
                Text(todo.text).font(.system(size: 13.5))
                    .strikethrough(todo.done, color: Look.faint)
                    .foregroundColor(todo.done ? Look.faint : .primary)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            if editingDue {
                dueEditor
            } else if let due = todo.due, !todo.done {
                HStack(spacing: 4) {
                    Image(systemName: "calendar").font(.system(size: 10))
                    Text(dueText(due)).font(.system(size: 11.5, weight: todo.dueState == .overdue ? .semibold : .regular).monospacedDigit())
                }
                .foregroundColor(dueColor)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(todo.dueState == .overdue ? Look.accent.opacity(0.6) : Look.hairline, lineWidth: 1))
            }
            if model.pendingDelete == todo.id {
                Text(tr("⌫ again to delete", "もう一度 ⌫ で消す")).font(.system(size: 11.5)).foregroundColor(Look.accent)
            }
        }
        .modifier(CardBackground(selected: selected, hover: hover))
        // grabbed: lifted off the board
        .scaleEffect(grabbed ? 1.035 : 1)
        .rotationEffect(.degrees(grabbed ? -1.2 : 0))
        .shadow(color: .black.opacity(grabbed ? 0.28 : 0), radius: grabbed ? 14 : 0, y: grabbed ? 8 : 0)
        .zIndex(grabbed ? 1 : 0)
        .animation(.spring(response: 0.22, dampingFraction: 0.7), value: grabbed)
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { if !todo.done { model.startEdit(todo.id) } }
        .onTapGesture { model.selection = item }
        .contextMenu {
            if !todo.done {
                Button(tr("Set Deadline…  d", "期限…  d")) { model.startDue(todo.id) }
                Button(tr("Edit  e", "書き直す  e")) { model.startEdit(todo.id) }
                Button(tr("Finish  x", "完了  x")) { model.finish(todo.id) }
            }
            Button(tr("Delete", "消す")) { model.change(["rm", String(todo.id)]) }
        }
    }

    private var dueColor: Color {
        switch todo.dueState {
        case .overdue: return Look.accent
        case .today: return .primary
        default: return Look.faint
        }
    }

    /// Lives in the card, so it stays open until Enter, Esc or a choice.
    private var dueEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(tr("12/20 15:00, tomorrow, fri", "12/20 15:00、明日 9時、金曜"), text: $model.draft)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .padding(.horizontal, 8).frame(height: 24)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Look.accent, lineWidth: 1))
                .focused(field, equals: .editDue(todo.id))
                .onSubmit { model.submitDue(todo.id, model.draft) }
            HStack(spacing: 10) {
                ForEach([(tr("Today", "今日"), "today"), (tr("Tomorrow", "明日"), "tomorrow"), ("+3d", "+3d"), ("+1w", "+1w"),
                         (tr("None", "なし"), "none")], id: \.1) { item in
                    Button(item.0) { model.submitDue(todo.id, item.1) }
                        .buttonStyle(.plain).font(.system(size: 11.5)).foregroundColor(.primary)
                }
            }
        }
    }
}

struct LinearCard: View {
    let issue: LinearIssue
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(issue.identifier).font(.system(size: 11, design: .monospaced)).foregroundColor(Look.faint)
                Spacer()
                Text(issue.stateName).font(.system(size: 11))
                    .foregroundColor(issue.stateType == "started" ? .primary : Look.faint)
            }
            Text(issue.title).font(.system(size: 13.5)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            if let d = issue.dueDate, let due = Due(d) {
                HStack(spacing: 4) {
                    Image(systemName: "calendar").font(.system(size: 10))
                    Text(dueText(due)).font(.system(size: 11.5))
                }
                .foregroundColor(Look.faint)
            }
        }
        .modifier(CardBackground(selected: selected, hover: hover))
        .onHover { hover = $0 }
        .onTapGesture(perform: action)
        .help(tr("Open in Linear (↵)", "Linear で開く（↵）"))
    }
}
