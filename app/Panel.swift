// The launcher window: a find input at the top, a board below (the columns of `shuin status`, then
// Linear), and a bar of keys at the bottom. Everything works from the keyboard: h/j/k/l move between
// cards, Space grabs a card (then h/j/k/l carry it), Enter opens it (title, details, deadline), x
// finishes, d sets the deadline, n writes a new card in the column, t moves to the top, ⌫ twice
// deletes, f finds, ⌘, edits the columns, ⌘K or : opens the command palette, Esc goes back / closes.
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
    /// ? — every key, for when you do not remember (also shown the first time)
    @Published var helpOpen = false
    @Published var paletteIndex = 0
    /// Space grabs the selected card; while grabbed, h/j/k/l move the card instead of the selection.
    @Published var grab = Grab()
    /// The highlighted choice under the deadline editor (今日・明日・+3d・+1w・なし).
    @Published var dueChoice = 0
    /// The highlighted choice of the priority picker (緊急・高・中・低・なし).
    @Published var priorityChoice = 0
    /// The highlighted choice of the repeat picker (なし・毎日・平日・毎週・毎月).
    @Published var repeatChoice = 0
    /// How the cards are ordered (s), and the picker for it.
    @Published var sort = SortOrder(rawValue: UserDefaults.standard.string(forKey: SortOrder.key) ?? "") ?? .manual
    @Published var sortOpen = false
    @Published var sortIndex = 0
    /// The workspace shown (a separate board), the list of them, and the picker (w or Shift+Space; n makes one).
    @Published var space = UserDefaults.standard.string(forKey: "space") ?? mainSpace
    @Published var spaces = [mainSpace]
    @Published var spacesOpen = false
    @Published var spacesIndex = 0
    /// The to-do open in the detail view (Enter on a card).
    @Published var detail: Int?
    /// The column settings (⌘,).
    @Published var settingsOpen = false
    @Published var settingsIndex = 0
    @Published var pendingStatusDelete: String?
    /// The name being typed in the column settings is for a new column (else a rename).
    @Published var addingStatus = false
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

    var lanes: [Lane] { boardLanes(snapshot, linear: hasLinearKey) }

    var columns: [[NavItem]] {
        boardColumns(visible, doneLimit: doneShownLimit, linear: hasLinearKey ? visibleLinear.map(\.identifier) : nil, sort: sort)
    }

    func status(of t: Todo) -> BoardStatus { snapshot.status(of: t) }

    func todo(_ id: Int) -> Todo? { snapshot.todos.first { $0.id == id } }

    func refresh() {
        DispatchQueue.global(qos: .utility).async { [cliPath] in
            let r = runCLI(cliPath, spaceArgs(self.space) + ["json"])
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
        let space = self.space
        DispatchQueue.global(qos: .userInitiated).async { [cliPath] in
            let r = runCLI(cliPath, spaceArgs(space) + args)
            DispatchQueue.main.async {
                self.lastError = r.ok ? nil : r.err.replacingOccurrences(of: "shuin: ", with: "")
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
        settingsOpen = false
        spacesOpen = false
        detail = nil
        pendingDelete = nil
        refreshSpaces()
        lastError = nil
        if gridPosition(selection, in: columns) == nil { selection = gridMoved(nil, in: columns, dx: 0, dy: 0) }
    }

    func finish(_ id: Int) { follow = .done(id); change(["done", String(id)]) }
    func top(_ id: Int) { change(["top", String(id)]) }

    /// Carry the selected card one column left (-1) or right (+1).
    func moveCard(dir: Int) {
        let id: Int
        switch selection {
        case .todo(let i), .done(let i): id = i
        default: return
        }
        let from: Int?
        if let (c, _) = gridPosition(selection, in: columns) {
            from = c
        } else if let t = todo(id) {
            from = lanes.firstIndex(of: .status(status(of: t)))   // the detail view (filtered out of the board)
        } else {
            from = nil
        }
        guard let from, let to = moveTarget(lanes: lanes, from: from, dir: dir) else { return }
        follow = to.kind == .done ? .done(id) : .todo(id)
        change(["move", String(id), to.id])
    }

    // MARK: detail (Enter on a card)

    func openDetail(_ id: Int) {
        detail = id
        focus = .list
    }

    func startNote(_ id: Int) {
        draft = todo(id)?.note ?? ""
        focus = .editNote(id)
    }

    /// Saves the details (Esc or ⌘↵ in the editor, or closing the window).
    func submitNote(_ id: Int) {
        let text = draft
        focus = .list
        if text.trimmingCharacters(in: .whitespacesAndNewlines) == (todo(id)?.note ?? "") { return }
        change(["note", String(id), "--", text])
    }

    /// Before the window hides: keep details being written.
    func willHide() {
        if case .editNote(let id) = focus { submitNote(id) }
        focus = .list
        grab.drop()
    }

    // MARK: column settings (⌘,)

    func openSettings() {
        paletteOpen = false
        settingsOpen = true
        settingsIndex = 0
        pendingStatusDelete = nil
        focus = .list
    }

    private var settingsStatus: BoardStatus? {
        snapshot.statuses.indices.contains(settingsIndex) ? snapshot.statuses[settingsIndex] : nil
    }

    func submitStatusName() {
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { focus = .list; return }
        if addingStatus {
            change(["status", "add", name, "--kind", "started"]) { ok in
                if ok {
                    self.focus = .list
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        if let i = self.snapshot.statuses.firstIndex(where: { $0.name == name }) { self.settingsIndex = i }
                    }
                }
            }
        } else if let st = settingsStatus {
            change(["status", "rename", st.id, name]) { ok in if ok { self.focus = .list } }
        }
    }

    func startAddingStatus() {
        addingStatus = true
        draft = ""
        focus = .statusName
    }

    func startRenamingStatus() {
        guard let st = settingsStatus else { return }
        addingStatus = false
        draft = st.name
        focus = .statusName
    }

    func moveStatus(_ st: BoardStatus, to: Int) {
        guard let from = snapshot.statuses.firstIndex(of: st), snapshot.statuses.indices.contains(to) else { return }
        change(["status", to > from ? "right" : "left", st.id]) { ok in if ok { self.settingsIndex = to } }
    }

    func setStatusKind(_ st: BoardStatus, _ kind: StatusKind) {
        guard kind != st.kind else { return }
        change(["status", "kind", st.id, kind.rawValue])
    }

    func removeStatus(_ st: BoardStatus) {
        pendingStatusDelete = nil
        change(["status", "rm", st.id]) { ok in
            if ok { self.settingsIndex = max(0, min(self.settingsIndex, self.snapshot.statuses.count - 2)) }
        }
    }

    /// j/k choose, J/K reorder, Enter renames, n adds, t changes the kind, ⌫ twice removes, Esc goes back.
    private func settingsKey(_ e: NSEvent) -> Bool {
        let all = snapshot.statuses
        let c = e.characters ?? ""
        if c != "\u{7f}" && e.keyCode != KeyCode.delete { pendingStatusDelete = nil }
        switch (c, e.keyCode) {
        case (_, KeyCode.down), ("j", _): settingsIndex = min(settingsIndex + 1, all.count - 1)
        case (_, KeyCode.up), ("k", _): settingsIndex = max(settingsIndex - 1, 0)
        case ("J", _), ("K", _):
            guard let st = settingsStatus else { break }
            let dir = c == "J" ? 1 : -1
            let to = settingsIndex + dir
            guard all.indices.contains(to) else { break }
            change(["status", dir == 1 ? "right" : "left", st.id]) { ok in if ok { self.settingsIndex = to } }
        case (_, KeyCode.enter), ("e", _), ("r", _):
            guard let st = settingsStatus else { break }
            addingStatus = false
            draft = st.name
            focus = .statusName
        case ("i", _), ("n", _), ("a", _):
            addingStatus = true
            draft = ""
            focus = .statusName
        case ("t", _):
            guard let st = settingsStatus else { break }
            change(["status", "kind", st.id, st.kind.next.rawValue])
        case (_, KeyCode.delete):
            guard let st = settingsStatus else { break }
            if pendingStatusDelete == st.id {
                pendingStatusDelete = nil
                change(["status", "rm", st.id]) { ok in
                    if ok { self.settingsIndex = max(0, min(self.settingsIndex, self.snapshot.statuses.count - 2)) }
                }
            } else {
                pendingStatusDelete = st.id
            }
        default: break
        }
        return true
    }

    /// Shift+J / Shift+K: move the grabbed card down / up in its column.
    func moveCardVertically(dir: Int) {
        if case .done = selection { return }  // Done is always in the order they were finished
        if sort != .manual {
            lastError = tr("Sorted by “\(sort.title)”: press s and pick “As you arranged them” to move cards up and down.",
                           "「\(sort.title)」で並べています。上下に動かすには s で「自分で並べた順」に。")
            return
        }
        guard let (id, other) = swapNeighbor(selection, in: columns, dir: dir) else { return }
        follow = .todo(id)
        change(["swap", String(id), String(other)])
    }

    func startDue(_ id: Int) {
        selection = .todo(id)
        // Starts empty, so h / l pick a choice; typing writes a date instead.
        draft = ""
        dueChoice = 0
        focus = .editDue(id)
    }

    func startPriority(_ id: Int) {
        priorityChoice = priorityChoiceIndex(todo(id)?.priority ?? 0)
        focus = .editPriority(id)
    }

    func setPriority(_ id: Int, _ value: Int) {
        focus = .list
        change(["priority", String(id), String(value)])
    }

    /// h / l pick, Enter sets, 1–4 set at once (0: none), Esc cancels.
    private func priorityKey(_ e: NSEvent, _ id: Int) -> Bool {
        let c = e.charactersIgnoringModifiers ?? ""
        if c == "h" || e.keyCode == KeyCode.left { priorityChoice = max(priorityChoice - 1, 0) }
        else if c == "l" || e.keyCode == KeyCode.right { priorityChoice = min(priorityChoice + 1, priorityPresets.count - 1) }
        else if e.keyCode == KeyCode.enter || e.keyCode == KeyCode.space { setPriority(id, priorityPresets[priorityChoice].value) }
        else if let n = Int(c), (0...4).contains(n) { setPriority(id, n) }
        return true
    }

    func startRepeat(_ id: Int) {
        repeatChoice = repeatChoiceIndex(todo(id)?.repeatRule)
        focus = .editRepeat(id)
    }

    func setRepeat(_ id: Int, _ value: String) {
        focus = .list
        change(["repeat", String(id), value])
    }

    /// h / l pick, Enter sets, Esc cancels.
    private func repeatKey(_ e: NSEvent, _ id: Int) -> Bool {
        let c = e.charactersIgnoringModifiers ?? ""
        if c == "h" || e.keyCode == KeyCode.left { repeatChoice = max(repeatChoice - 1, 0) }
        else if c == "l" || e.keyCode == KeyCode.right { repeatChoice = min(repeatChoice + 1, repeatPresets.count - 1) }
        else if e.keyCode == KeyCode.enter || e.keyCode == KeyCode.space { setRepeat(id, repeatPresets[repeatChoice].value) }
        else if let n = Int(c), n >= 1, n <= repeatPresets.count { setRepeat(id, repeatPresets[n - 1].value) }
        return true
    }

    func startEdit(_ id: Int) {
        selection = .todo(id)
        draft = todo(id)?.text ?? ""
        focus = .editText(id)
    }

    func submitDue(_ id: Int, _ when: String) {
        var w = when.trimmingCharacters(in: .whitespaces)
        if w.isEmpty { w = duePresets[dueChoice].when }  // nothing typed: the highlighted choice
        change(["due", String(id), w]) { ok in if ok { self.focus = .list } }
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

    /// Enter in the find input: back to the board, on the first match.
    func submitInput() {
        focus = .list
        selection = gridMoved(nil, in: columns, dx: 0, dy: 0)
    }

    /// n: write a new card in the column you are on (or in `lane`, from a column's +).
    /// The new card goes right under this one; nil: at the top of its column.
    @Published var newAfter: Int?

    /// i: write a new card right under the selected one (in an empty column, or from the column's +
    /// or the top bar, at the top), so it appears where you are looking.
    func startNew(in lane: Int? = nil) {
        detail = nil
        settingsOpen = false
        let pos = gridPosition(selection, in: columns)
        let st = newCardStatus(lanes: lanes, at: lane ?? pos?.0)
        let col = lanes.firstIndex(of: .status(st)) ?? 0
        if lane == nil, let pos, pos.0 == col, case .todo(let id) = selection { newAfter = id } else { newAfter = nil }
        draft = ""
        focus = .newCard(col)
    }

    /// Enter on a new card: add it ("text @deadline") in that column. Then select it.
    func submitNew(column: Int) {
        let (text, due) = splitDue(draft)
        guard !text.isEmpty else { focus = .list; return }
        var args = ["add"]
        if let after = newAfter { args += ["--after", String(after)] } else if sort == .manual { args.append("--top") }
        if let due { args += ["--due", due] }
        args += ["--", text]
        let st = lanes.indices.contains(column) ? lanes[column].status : nil
        let firstTodo = snapshot.statuses.first { $0.kind == .todo }
        let move = st.flatMap { $0 == firstTodo ? nil : $0.id }  // the first To do column is where add puts it
        let sp = spaceArgs(space)
        DispatchQueue.global(qos: .userInitiated).async { [cliPath] in
            let r = runCLI(cliPath, sp + args)
            let id = addedID(r.out)
            if r.ok, let move, let id { _ = runCLI(cliPath, sp + ["move", String(id), move]) }
            DispatchQueue.main.async {
                self.lastError = r.ok ? nil : r.err.replacingOccurrences(of: "shuin: ", with: "")
                if r.ok {
                    self.draft = ""
                    self.focus = .list
                    if let id { self.follow = .todo(id) }
                    if self.tutorial == .new { self.completeTutorialStep() }
                }
                self.refresh()
            }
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

    // MARK: workspaces (w or Shift+Space to switch, n in the picker for a new one)

    func refreshSpaces() {
        DispatchQueue.global(qos: .utility).async { [cliPath] in
            let r = runCLI(cliPath, ["space"])
            let list = r.out.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
            DispatchQueue.main.async {
                if r.ok, !list.isEmpty, list != self.spaces { self.spaces = list }
                if !self.spaces.contains(self.space) { self.switchSpace(mainSpace) }
            }
        }
    }

    func openSpaces() {
        refreshSpaces()
        paletteOpen = false
        sortOpen = false
        settingsOpen = false
        detail = nil
        spacesIndex = spaces.firstIndex(of: space) ?? 0
        spacesOpen = true
    }

    /// n in the picker (or its + button): name a new workspace.
    func startNewSpace() {
        openSpaces()
        draft = ""
        focus = .spaceName
    }

    func switchSpace(_ name: String) {
        spacesOpen = false
        focus = .list
        guard name != space else { return }
        space = name
        UserDefaults.standard.set(name, forKey: "space")
        snapshot = Snapshot(bar: "☐", todos: [])
        selection = nil
        detail = nil
        settingsOpen = false
        lastError = nil
        refresh()
    }

    func submitSpaceName() {
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { focus = .list; return }
        DispatchQueue.global(qos: .userInitiated).async { [cliPath] in
            let r = runCLI(cliPath, ["space", "add", name])
            DispatchQueue.main.async {
                self.lastError = r.ok ? nil : r.err.replacingOccurrences(of: "shuin: ", with: "")
                guard r.ok else { return }
                self.draft = ""
                if !self.spaces.contains(name) { self.spaces.append(name) }
                self.switchSpace(name)
                self.refreshSpaces()
            }
        }
    }

    /// j/k move, Enter or a number switches, n makes a new one, Esc (or w) closes.
    private func spacesKey(_ e: NSEvent) -> Bool {
        let c = e.charactersIgnoringModifiers ?? ""
        let n = spaces.count
        switch e.keyCode {
        case KeyCode.escape: spacesOpen = false
        case KeyCode.enter: if spaces.indices.contains(spacesIndex) { switchSpace(spaces[spacesIndex]) }
        case KeyCode.down: spacesIndex = min(spacesIndex + 1, n - 1)
        case KeyCode.up: spacesIndex = max(spacesIndex - 1, 0)
        case KeyCode.space where e.modifierFlags.contains(.shift): if !e.isARepeat { spacesOpen = false }
        case KeyCode.space: if spaces.indices.contains(spacesIndex) { switchSpace(spaces[spacesIndex]) }
        default:
            if c == "j" { spacesIndex = min(spacesIndex + 1, n - 1) }
            else if c == "k" { spacesIndex = max(spacesIndex - 1, 0) }
            else if c == "w" { spacesOpen = false }
            else if c == "i" || c == "n" { draft = ""; focus = .spaceName }
            else if let d = Int(c), d >= 1, d <= n { switchSpace(spaces[d - 1]) }
        }
        return true
    }

    // MARK: sort (s)

    func openSort() {
        sortIndex = SortOrder.allCases.firstIndex(of: sort) ?? 0
        sortOpen = true
    }

    func setSort(_ o: SortOrder) {
        sortOpen = false
        lastError = nil
        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { sort = o }
        UserDefaults.standard.set(o.rawValue, forKey: SortOrder.key)
    }

    /// j/k move, Enter or a number picks, Esc (or s) closes.
    private func sortKey(_ e: NSEvent) -> Bool {
        let all = SortOrder.allCases
        let c = e.charactersIgnoringModifiers ?? ""
        switch e.keyCode {
        case KeyCode.escape: sortOpen = false
        case KeyCode.enter, KeyCode.space: setSort(all[sortIndex])
        case KeyCode.down: sortIndex = min(sortIndex + 1, all.count - 1)
        case KeyCode.up: sortIndex = max(sortIndex - 1, 0)
        default:
            if c == "j" { sortIndex = min(sortIndex + 1, all.count - 1) }
            else if c == "k" { sortIndex = max(sortIndex - 1, 0) }
            else if c == "s" { sortOpen = false }
            else if let n = Int(c), n >= 1, n <= all.count { setSort(all[n - 1]) }
        }
        return true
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
        case .help: openHelp()
        case .tutorial: startTutorial()
        case .new: startNew()
        case .spaces: openSpaces()
        case .columns: openSettings()
        case .refresh: refresh(); refreshLinear(force: true)
        default: runCommand(c)
        }
    }

    func openHelp() {
        paletteOpen = false; sortOpen = false; spacesOpen = false; settingsOpen = false; detail = nil
        helpOpen = true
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
    // MARK: tutorial

    /// The step being taught; nil when the tutorial is not running.
    @Published var tutorial: TutorialStep?
    /// Where to go back to when it ends.
    private var tutorialReturn = mainSpace
    /// The card of each step on the tutorial board.
    private var tutorialCardIDs: [TutorialStep: Int] = [:]
    /// The column a grabbed card started in (the carry step needs it to change).
    private var tutorialGrabColumn: Int?

    /// Make a fresh board of sample cards in its own workspace and switch to it.
    func startTutorial() {
        if space != tutorialSpace { tutorialReturn = space }
        paletteOpen = false; helpOpen = false; sortOpen = false; spacesOpen = false; settingsOpen = false; detail = nil
        let cli = cliPath
        DispatchQueue.global(qos: .userInitiated).async {
            _ = runCLI(cli, ["space", "rm", tutorialSpace, "--force"])
            let sp = spaceArgs(tutorialSpace)
            var ids: [TutorialStep: Int] = [:]
            for (n, (text, state)) in tutorialCards.enumerated() {
                let r = runCLI(cli, sp + ["add", "--", text])
                guard let id = addedID(r.out) else { continue }
                if let step = TutorialStep(rawValue: n), step.card == text { ids[step] = id }
                if state == "doing" { _ = runCLI(cli, sp + ["start", String(id)]) }
                if state == "done" { _ = runCLI(cli, sp + ["done", String(id)]) }
            }
            DispatchQueue.main.async {
                self.tutorialCardIDs = ids
                self.switchSpace(tutorialSpace)
                self.tutorial = .move
                self.follow = .todo(1)
            }
        }
    }

    /// Back to the user's own board; the sample board is removed.
    func endTutorial() {
        tutorial = nil
        grab = Grab()
        switchSpace(tutorialReturn)
        let cli = cliPath
        DispatchQueue.global(qos: .utility).async { _ = runCLI(cli, ["space", "rm", tutorialSpace, "--force"]) }
    }

    /// The step was done: its card is finished (moves to Done), then on to the next.
    func completeTutorialStep() {
        guard let t = tutorial else { return }
        if let id = tutorialCardIDs[t], snapshot.todos.first(where: { $0.id == id })?.done != true {
            change(["done", String(id)])
        }
        nextTutorialStep()
    }

    /// Go to the next step (also the "skip" button: the card stays open).
    func nextTutorialStep() {
        guard let t = tutorial else { return }
        tutorial = TutorialStep(rawValue: t.rawValue + 1) ?? .end
    }

    private struct Probe {
        var selection: NavItem?
        var column: Int?
        var grabbing: Bool
        var detail: Int?
        var focus: Focus
    }

    private var probe: Probe {
        Probe(selection: selection, column: gridPosition(selection, in: columns)?.0, grabbing: grab.active, detail: detail, focus: focus)
    }

    /// After a key: did it do what the current step asks?
    private func tutorialObserve(_ e: NSEvent, before b: Probe) {
        guard let step = tutorial else { return }
        let a = probe
        if !b.grabbing && a.grabbing { tutorialGrabColumn = b.column }
        let c = e.charactersIgnoringModifiers ?? ""
        var done = false
        switch step {
        case .move:
            done = ["j", "k"].contains(c) || e.keyCode == KeyCode.up || e.keyCode == KeyCode.down
            done = done && a.selection != b.selection && a.column == b.column
        case .column:
            done = !a.grabbing && a.column != nil && b.column != nil && a.column != b.column
        case .new:
            break  // submitNew moves it on
        case .carry:
            done = b.grabbing && !a.grabbing && tutorialGrabColumn != nil && a.column != tutorialGrabColumn
        case .open:
            done = b.detail != nil && a.detail == nil
        case .finish:
            done = c == "x" && b.focus == .list
        case .end:
            break
        }
        if done { completeTutorialStep() }
    }

    func handleKeyUp(_ e: NSEvent) {
        let before = probe
        handleKeyUpInner(e)
        tutorialObserve(e, before: before)
    }

    private func handleKeyUpInner(_ e: NSEvent) {
        if e.keyCode == KeyCode.space { grab.spaceUp() }
    }

    /// True while an input method has unconfirmed (marked) text in the focused field.
    private func imeComposing() -> Bool {
        (NSApp.keyWindow?.firstResponder as? NSTextInputClient)?.hasMarkedText() ?? false
    }

    /// Handle a key typed while the window is open. Returns false to let a text field have it.
    /// Whether a text field is in use is decided by `focus` (the model), not by AppKit's first
    /// responder, so h/j/k/l never end up typed into the input by accident.
    func handleKey(_ e: NSEvent, typing: Bool) -> Bool {
        // the last step: Enter finishes the tutorial
        if tutorial == .end && e.keyCode == KeyCode.enter && focus == .list && detail == nil {
            endTutorial()
            return true
        }
        let before = probe
        let handled = handleKeyInner(e, typing: typing)
        tutorialObserve(e, before: before)
        return handled
    }

    private func handleKeyInner(_ e: NSEvent, typing: Bool) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .control, .option])
        if helpOpen {
            // any key closes it; ⌘ keys still do their thing
            helpOpen = false
            return !mods.contains(.command)
        }
        if paletteOpen { return paletteKey(e) }
        if sortOpen { return sortKey(e) }
        if spacesOpen && focus != .spaceName { return spacesKey(e) }
        if mods == [.command] && e.charactersIgnoringModifiers == "k" {
            openPalette(); return true
        }
        if mods == [.command] && e.charactersIgnoringModifiers == "," {
            if settingsOpen { settingsOpen = false } else { openSettings() }
            return true
        }
        // ⌘↵ saves the details
        if mods == [.command], e.keyCode == KeyCode.enter, case .editNote(let id) = focus {
            submitNote(id); return true
        }
        if e.keyCode == KeyCode.escape {
            if grab.active {
                grab.drop()
            } else if case .editNote(let id) = focus {
                submitNote(id)       // like Linear: the details are kept when you leave them
            } else if focus == .add && !newText.isEmpty {
                newText = ""
            } else if focus != .list {
                focus = .list
            } else if settingsOpen {
                settingsOpen = false
            } else if detail != nil {
                detail = nil
                pendingDelete = nil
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
        // the deadline editor: while nothing is typed, h / l (← / →) pick 今日・明日・+3d・+1w・なし
        if case .editDue = focus, draft.isEmpty, mods.isEmpty {
            let c = e.charactersIgnoringModifiers ?? ""
            if c == "h" || e.keyCode == KeyCode.left { dueChoice = duePresetMoved(dueChoice, by: -1); return true }
            if c == "l" || e.keyCode == KeyCode.right { dueChoice = duePresetMoved(dueChoice, by: 1); return true }
        }
        if case .editPriority(let id) = focus, mods.isEmpty { return priorityKey(e, id) }
        if case .editRepeat(let id) = focus, mods.isEmpty { return repeatKey(e, id) }
        if mods == [.command] && e.charactersIgnoringModifiers == "r" { refresh(); refreshLinear(force: true); return true }
        // Enter confirms a one-line field here, not through the field itself: it works even when
        // AppKit has not made the field the first responder (the deadline could not be set before).
        // While Japanese (or any IME) text is being converted, Enter confirms the conversion: leave it
        // to the field. Taking it here sent an empty name (a new status could not be added).
        if e.keyCode == KeyCode.enter && mods.isEmpty && !e.modifierFlags.contains(.shift) && !imeComposing() {
            switch focus {
            case .editDue(let id): submitDue(id, draft); return true
            case .editText(let id): submitEdit(id); return true
            case .newCard(let c): submitNew(column: c); return true
            case .statusName: submitStatusName(); return true
            case .spaceName: submitSpaceName(); return true
            case .add: submitInput(); return true
            default: break
            }
        }
        if e.keyCode == KeyCode.tab && mods.isEmpty && !settingsOpen && detail == nil {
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
        // A field is meant to be typed in but did not get the keyboard: put the keys in ourselves, so
        // typing never goes nowhere (Japanese input needs the real field; it gets focused meanwhile).
        if focus != .list && !typing && mods.isEmpty && focus != .add {
            if case .editPriority = focus { return true }
            if case .editRepeat = focus { return true }
            if e.keyCode == KeyCode.delete {
                if !draft.isEmpty { draft.removeLast() }
                return true
            }
            if let c = e.characters, !c.isEmpty, c.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                draft += c   // (focusing the field now would select what was typed and the next key would replace it)
                return true
            }
        }
        // In a text field: typing, Enter (submits there) and ⌘-shortcuts belong to it
        if focus != .list { return false }
        // ⌘⌫ deletes, as in Linear (press it again to confirm; ⌫⌫ works too)
        if mods == [.command] && e.keyCode == KeyCode.delete {
            let target: Int?
            if let id = detail { target = id } else if case .todo(let i) = selection { target = i } else if case .done(let i) = selection { target = i } else { target = nil }
            guard let id = target else { return true }
            if pendingDelete == id {
                pendingDelete = nil
                if detail == id { detail = nil }
                change(["rm", String(id)])
            } else {
                pendingDelete = id
            }
            return true
        }
        guard mods.isEmpty else { return false }
        if typing { NSApp.keyWindow?.makeFirstResponder(nil) }  // a stray focused field must not eat h/j/k/l
        // Shift+Space: the workspaces, to switch (Space alone grabs a card). n there makes a new one.
        if e.keyCode == KeyCode.space && e.modifierFlags.contains(.shift) {
            if !e.isARepeat { openSpaces() }
            return true
        }
        if settingsOpen { return settingsKey(e) }
        if let id = detail { return detailKey(e, id) }
        if e.keyCode == KeyCode.space {
            if !e.isARepeat {
                // to-dos and done ones can be grabbed (a done one is carried back with h); Linear cards cannot
                let canGrab: Bool
                switch selection {
                case .todo, .done: canGrab = true
                default: canGrab = false
                }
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
        case .new: startNew()
        case .find: finding = true; focus = .add
        case .palette: openPalette()
        case .help: openHelp()
        case .refresh: refresh(); refreshLinear(force: true)
        case .finish:
            switch selection {
            case .todo(let id): finish(id)
            case .done(let id): follow = .todo(id); change(["undo", String(id)])
            default: break
            }
        case .activate:  // Enter: open the card (a Linear issue opens in the browser)
            switch selection {
            case .todo(let id), .done(let id): openDetail(id)
            case .linear(let ident): open(ident)
            case nil: selection = gridMoved(nil, in: cols, dx: 0, dy: 0)
            }
        case .dueDate: if case .todo(let id) = selection { startDue(id) }
        case .priority: if case .todo(let id) = selection { startPriority(id) }
        case .repeats: if case .todo(let id) = selection { startRepeat(id) }
        case .sort: openSort()
        case .spaces: openSpaces()
        case .edit:
            switch selection {
            case .todo(let id), .done(let id): startEdit(id)
            default: break
            }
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

    /// In the detail view: e / Enter edit the title, i the details, d the deadline, x finishes,
    /// H / L (or Space + h / l) carry it to the next column, ⌫ twice deletes, Esc goes back.
    private func detailKey(_ e: NSEvent, _ id: Int) -> Bool {
        let c = e.characters ?? ""
        if e.keyCode != KeyCode.delete { pendingDelete = nil }
        switch (c, e.keyCode) {
        case (_, KeyCode.enter), ("e", _), ("r", _): startEdit(id)
        case ("i", _), ("o", _), ("a", _): startNote(id)
        case ("d", _): startDue(id)
        case ("p", _): startPriority(id)
        case ("R", _): startRepeat(id)
        case ("x", _):
            if todo(id)?.done == true { change(["undo", String(id)]) } else { change(["done", String(id)]) }
        case ("H", _), ("h", _): moveCard(dir: -1)
        case ("L", _), ("l", _): moveCard(dir: 1)
        case (_, KeyCode.delete):
            if pendingDelete == id {
                pendingDelete = nil
                detail = nil
                change(["rm", String(id)])
            } else {
                pendingDelete = id
            }
        default: break
        }
        return true
    }
}

// MARK: - Look
// Black at 90 %, hairlines and greys; red (#E5484D) is the concept colour, used where something needs
// you: the selected card, overdue, done, a grabbed card's glow. Each column sits on a faint lane, as in
// Linear; "started" columns take amber so the board reads at a glance.

enum Look {
    static let width: CGFloat = 1040   // a board needs room: four columns
    static let height: CGFloat = 620
    static let radius: CGFloat = 12
    static let cardRadius: CGFloat = 8
    /// The concept colour: red, used sparingly.
    static let accent = Color(red: 0xE5 / 255, green: 0x48 / 255, blue: 0x4D / 255)
    static let started = Color(red: 0xF2 / 255, green: 0xBE / 255, blue: 0x4A / 255)
    /// Pure black at 90 %, so what is behind shows through just a little. Always dark.
    static let surface = Color.black.opacity(0.9)
    static let lane = Color.white.opacity(0.028)
    static let card = Color(white: 0.105)
    static let hairline = Color.primary.opacity(0.08)
    static let faint = Color.secondary.opacity(0.75)
    static let minColumn: CGFloat = 230
}

struct PanelView: View {
    @ObservedObject var model: AppModel
    var actions: PanelActions
    @FocusState private var field: Focus?

    var body: some View {
        VStack(spacing: 0) {
            input
            Rectangle().fill(Look.hairline).frame(height: 1)
            if let step = model.tutorial { TutorialBanner(step: step, model: model) }
            Group {
                if model.helpOpen {
                    HelpView().frame(maxHeight: .infinity, alignment: .top)
                } else if model.paletteOpen {
                    palette.frame(maxHeight: .infinity, alignment: .top)
                } else if model.sortOpen {
                    sortPicker.frame(maxHeight: .infinity, alignment: .top)
                } else if model.spacesOpen {
                    spacesPicker.frame(maxHeight: .infinity, alignment: .top)
                } else if model.settingsOpen {
                    ColumnSettings(model: model, field: $field)
                } else if let id = model.detail, let t = model.todo(id) {
                    DetailView(todo: t, model: model, field: $field)
                } else {
                    board
                }
            }
            .frame(maxHeight: .infinity)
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
            if f == .list {
                DispatchQueue.main.async { NSApp.keyWindow?.makeFirstResponder(nil) }
            } else {
                // The field often appears in the same update (the name of a new status, the deadline):
                // focusing it before it exists does nothing, so try again once it is on screen.
                for delay in [0.03, 0.1, 0.25] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                        if model.focus == f && field != f { field = f }
                    }
                }
            }
        }
        .onChange(of: field) { f in
            if let f, model.focus != f { model.focus = f }
        }
        .onChange(of: model.newText) { _ in model.queryChanged() }

    }

    // MARK: input

    private var input: some View {
        HStack(spacing: 10) {
            // the workspace: click (or w / Shift+Space) to switch; n there for a new one
            Button {
                if model.spacesOpen { model.spacesOpen = false } else { model.openSpaces() }
            } label: {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 4).fill(Look.accent).frame(width: 16, height: 16)
                        .overlay(Text(String(spaceTitle(model.space).prefix(1))).font(.system(size: 10, weight: .bold)).foregroundColor(.white))
                    Text(spaceTitle(model.space)).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium)).foregroundColor(Look.faint)
                }
                .padding(.horizontal, 8).frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(tr("Workspaces  w or ⇧Space", "ワークスペース  w か ⇧Space"))
            Rectangle().fill(Look.hairline).frame(width: 1, height: 20)
            // Only takes keys after f or / (or a click), so h/j/k/l always move on the board
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .regular))
                .foregroundColor(model.focus == .add ? .primary : Look.faint)
                .frame(width: 16)
            TextField(tr("Find  (f)", "探す（f）"), text: $model.newText)
                .textFieldStyle(.plain)
                .font(.system(size: 17))
                .focused($field, equals: .add)
                .disabled(model.focus != .add)
                .onSubmit(model.submitInput)
            if !model.newText.isEmpty {
                Text(tr("\(model.columns.reduce(0) { $0 + $1.count }) found", "\(model.columns.reduce(0) { $0 + $1.count }) 件"))
                    .font(.system(size: 12)).foregroundColor(Look.faint)
            }
            // the same things as the keys, for the mouse
            HStack(spacing: 2) {
                ToolbarButton(icon: "plus", label: tr("New", "新しく"), key: "i") { model.startNew() }
                ToolbarButton(icon: "arrow.up.arrow.down", label: model.sort == .manual ? tr("Sort", "並び替え") : model.sort.title, key: "s") {
                    model.detail = nil; model.settingsOpen = false; model.paletteOpen = false
                    if model.sortOpen { model.sortOpen = false } else { model.openSort() }
                }
                ToolbarButton(icon: "rectangle.split.3x1", label: tr("Statuses", "ステータス"), key: "⌘,") {
                    model.sortOpen = false
                    if model.settingsOpen { model.settingsOpen = false } else { model.openSettings() }
                }
                ToolbarButton(icon: "command", label: tr("Commands", "コマンド"), key: "⌘K") {
                    model.sortOpen = false
                    if model.paletteOpen { model.paletteOpen = false } else { model.openPalette() }
                }
                ToolbarButton(icon: "questionmark.circle", label: tr("Keys", "使い方"), key: "?") {
                    if model.helpOpen { model.helpOpen = false } else { model.openHelp() }
                }
            }
        }
        .padding(.horizontal, 20)
        .frame(height: 54)
        .contentShape(Rectangle())
        .onTapGesture { model.detail = nil; model.settingsOpen = false; model.finding = true; model.focus = .add }
    }

    // MARK: board

    private var board: some View {
        let cols = model.columns
        let lanes = model.lanes
        return VStack(alignment: .leading, spacing: 0) {
            if model.failed {
                note(tr("Could not read the list: ", "一覧を読めませんでした: ") + model.cliPath, color: .red)
            }
            if let e = model.lastError { note(e, color: .red) }
            GeometryReader { geo in
                let w = max(Look.minColumn, (geo.size.width - 16 - CGFloat(lanes.count - 1) * 8) / CGFloat(max(lanes.count, 1)))
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 8) {
                            ForEach(Array(lanes.enumerated()), id: \.offset) { i, lane in
                                column(i, lane, cols.indices.contains(i) ? cols[i] : [])
                                    .frame(width: w, height: geo.size.height - 10)
                                    .id("lane-\(i)")
                            }
                        }
                        .padding(.horizontal, 8).padding(.top, 10)
                    }
                    .onChange(of: model.selection) { sel in
                        if let (c, _) = gridPosition(sel, in: model.columns) { withAnimation { proxy.scrollTo("lane-\(c)") } }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func column(_ i: Int, _ lane: Lane, _ items: [NavItem]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                StatusIcon(kind: lane.status?.kind)
                Text(lane.status?.title ?? "Linear").font(.system(size: 12.5, weight: .regular)).lineLimit(1)
                Text("\(items.count)").font(.system(size: 12)).foregroundColor(Look.faint)
                Spacer()
                if lane == .linear && model.linearLoading { ProgressView().controlSize(.mini) }
                if let s = lane.status, s.kind != .done {
                    Button { model.startNew(in: i) } label: {
                        Image(systemName: "plus").font(.system(size: 11, weight: .regular)).foregroundColor(Look.faint)
                    }
                    .buttonStyle(.plain)
                    .help(tr("New card here (i)", "ここに新しく（i）"))
                }
            }
            .padding(.horizontal, 12).frame(height: 36)
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 8) {
                        if lane == .linear, let e = model.linearError { note(e.message) }
                        if items.isEmpty && model.focus != .newCard(i) { emptyNote(lane) }
                        let writing = model.focus == .newCard(i)
                        let under = model.newAfter.map { NavItem.todo($0) }.flatMap { items.contains($0) ? $0 : nil }
                        if writing && under == nil { newCard(i).id("new") }
                        ForEach(items, id: \.self) { item in
                            card(item).id(item)
                            if writing && item == under { newCard(i).id("new") }
                        }
                    }
                    .padding(.horizontal, 8).padding(.top, 2).padding(.bottom, 16)  // room for a lifted card
                }
                .onChange(of: model.selection) { sel in
                    if let sel, items.contains(sel) { withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(sel) } }
                }
                // the cards moved (a grabbed card carried down, a new sort): keep the selected one in view
                .onChange(of: items) { now in
                    if let sel = model.selection, now.contains(sel) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(sel) }
                        }
                    }
                }
                .onChange(of: model.focus) { f in
                    if f == .newCard(i) { withAnimation { proxy.scrollTo("new") } }
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Look.lane))
    }

    /// The card being written after n. Enter adds it, Esc cancels; "@tomorrow 9:00" sets a deadline.
    private func newCard(_ i: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tr("New", "新しく")).font(.system(size: 11, design: .monospaced)).foregroundColor(Look.accent)
            TextField(tr("What to do  @tomorrow 9:00", "やること　@明日 9時 で期限"), text: $model.draft, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 13.5, weight: .regular)).lineLimit(1...4)
                .focused($field, equals: .newCard(i))
                .onSubmit { model.submitNew(column: i) }
            if let due = splitDue(model.draft).due {
                Text(due).font(.system(size: 11.5)).foregroundColor(Look.accent)
            }
        }
        .modifier(CardBackground(selected: true, hover: false))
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

    private func emptyNote(_ lane: Lane) -> some View {
        let s: String
        switch lane.status?.kind {
        case .todo: s = model.newText.isEmpty ? tr("Nothing here. i makes one.", "ありません。i で作れます。")
                                              : tr("No match.", "見つかりません。")
        case .started: s = tr("i makes one; Space + l carries one here.", "i で作る・space + l で運べます。")
        case .done: s = tr("Nothing yet.", "まだありません。")
        case nil: s = tr("No open issues.", "担当の課題はありません。")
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

    // MARK: workspace picker (w)

    private var spacesPicker: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(tr("Workspaces", "ワークスペース")).font(.system(size: 18, weight: .medium))
                Spacer()
                Button { model.draft = ""; model.focus = .spaceName } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus").font(.system(size: 11, weight: .medium))
                        Text(tr("New workspace", "新しいワークスペース")).font(.system(size: 12.5, weight: .regular))
                    }
                    .foregroundColor(.white).padding(.horizontal, 10).frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Look.accent))
                }
                .buttonStyle(.plain).help(tr("New workspace  n", "新しいワークスペース  n"))
            }
            .padding(.horizontal, 20).padding(.top, 18)
            Text(tr("Each workspace is a separate board: its own cards and statuses.", "ワークスペースごとに別のボードです（カードもステータスも別）。"))
                .font(.system(size: 12)).foregroundColor(Look.faint).padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 12)
            ForEach(Array(model.spaces.enumerated()), id: \.offset) { i, sp in
                let on = i == model.spacesIndex && model.focus != .spaceName
                HStack(spacing: 12) {
                    Text("\(i + 1)").font(.system(size: 11.5).monospacedDigit()).foregroundColor(Look.faint).frame(width: 16)
                    RoundedRectangle(cornerRadius: 4).fill(sp == model.space ? Look.accent : Color.primary.opacity(0.15)).frame(width: 18, height: 18)
                        .overlay(Text(String(spaceTitle(sp).prefix(1))).font(.system(size: 10.5, weight: .bold)).foregroundColor(.white))
                    Text(spaceTitle(sp)).font(.system(size: 14))
                    Spacer()
                    if sp == model.space { Image(systemName: "checkmark").font(.system(size: 12, weight: .medium)).foregroundColor(Look.accent) }
                }
                .padding(.horizontal, 10).frame(height: 38)
                .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.primary.opacity(0.07) : .clear))
                .overlay(alignment: .leading) {
                    if on { Capsule().fill(Look.accent).frame(width: 2.5).padding(.vertical, 10) }
                }
                .contentShape(Rectangle())
                .onTapGesture { model.switchSpace(sp) }
                .padding(.horizontal, 10)
            }
            if model.focus == .spaceName {
                HStack(spacing: 12) {
                    Text("+").font(.system(size: 13)).foregroundColor(Look.accent).frame(width: 16)
                    TextField(tr("New workspace name (e.g. Work, Home)", "新しいワークスペースの名前（例: 仕事・個人）"), text: $model.draft)
                        .textFieldStyle(.plain).font(.system(size: 14))
                        .focused($field, equals: .spaceName)
                        .onSubmit(model.submitSpaceName)
                    Button(tr("Make", "作る")) { model.submitSpaceName() }.buttonStyle(.plain)
                        .font(.system(size: 12.5, weight: .regular)).foregroundColor(Look.accent)
                    Button(tr("Cancel", "やめる")) { model.focus = .list }.buttonStyle(.plain)
                        .font(.system(size: 12.5)).foregroundColor(Look.faint)
                }
                .padding(.horizontal, 10).frame(height: 40)
                .background(RoundedRectangle(cornerRadius: 6).strokeBorder(Look.accent.opacity(0.6), lineWidth: 1))
                .padding(.horizontal, 10)
            }
            if let e = model.lastError { Text(e).font(.system(size: 12)).foregroundColor(.red).padding(.horizontal, 20).padding(.top, 8) }
        }
    }

    // MARK: sort picker (s)

    private var sortPicker: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(tr("Sort the cards by", "どの順に並べますか")).font(.system(size: 18, weight: .medium))
                .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 12)
            ForEach(Array(SortOrder.allCases.enumerated()), id: \.offset) { i, o in
                let on = i == model.sortIndex
                HStack(spacing: 12) {
                    Text("\(i + 1)").font(.system(size: 11.5).monospacedDigit()).foregroundColor(Look.faint).frame(width: 16)
                    Text(o.title).font(.system(size: 14))
                    Spacer()
                    if o == model.sort { Image(systemName: "checkmark").font(.system(size: 12, weight: .medium)).foregroundColor(Look.accent) }
                }
                .padding(.horizontal, 10).frame(height: 38)
                .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.primary.opacity(0.07) : .clear))
                .overlay(alignment: .leading) {
                    if on { Capsule().fill(Look.accent).frame(width: 2.5).padding(.vertical, 10) }
                }
                .contentShape(Rectangle())
                .onTapGesture { model.setSort(o) }
                .padding(.horizontal, 10)
            }
            Text(tr("Done columns always show the most recently finished first.", "終えたものの列は、いつも終えたのが新しい順です。"))
                .font(.system(size: 12)).foregroundColor(Look.faint).padding(.horizontal, 20).padding(.top, 10)
        }
    }

    // MARK: palette

    private var palette: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(tr("Commands", "コマンド")).font(.system(size: 10.5, weight: .medium)).foregroundColor(Look.faint)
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
            if model.sort != .manual { Text(" · " + model.sort.title).foregroundColor(Look.faint) }
            if s.overdue > 0 {
                Text(" · ").foregroundColor(Look.faint)
                Text(tr("\(s.overdue) overdue", "期限切れ \(s.overdue)")).fontWeight(.medium).foregroundColor(Look.accent)
            }
        }
    }

    /// Only the few keys that matter for where you are.
    private var hints: [(String, String)] {
        if model.helpOpen { return [(tr("any key", "どのキーでも"), tr("Close", "閉じる"))] }
        if model.paletteOpen { return [("↵", tr("Run", "実行")), ("esc", tr("Back", "戻る"))] }
        if model.sortOpen { return [("j k", tr("Choose", "選ぶ")), ("↵", tr("Sort", "並べる")), ("esc", tr("Back", "戻る"))] }
        if model.focus == .spaceName { return [("↵", tr("Make", "作る")), ("esc", tr("Cancel", "やめる"))] }
        if model.spacesOpen { return [("j k", tr("Choose", "選ぶ")), ("↵", tr("Switch", "切り替え")), ("i", tr("New", "新しく")), ("esc", tr("Back", "戻る"))] }
        if model.grabbing {
            return [("hjkl", tr("Move the card", "カードを動かす")), ("space", tr("Drop", "置く"))]
        }
        if case .newCard = model.focus { return [("↵", tr("Add", "作る")), ("@", tr("Deadline", "期限")), ("esc", tr("Cancel", "やめる"))] }
        if case .editText = model.focus { return [("↵", tr("Save", "保存")), ("esc", tr("Cancel", "やめる"))] }
        if case .editNote = model.focus { return [("esc", tr("Save", "保存して戻る")), ("⌘↵", tr("Save", "保存"))] }
        if case .editDue = model.focus { return [("h l", tr("Pick", "選ぶ")), ("↵", tr("Set", "決める")), ("esc", tr("Cancel", "やめる"))] }
        if case .editRepeat = model.focus { return [("h l", tr("Pick", "選ぶ")), ("↵", tr("Set", "決める")), ("esc", tr("Cancel", "やめる"))] }
        if case .editPriority = model.focus { return [("h l", tr("Pick", "選ぶ")), ("1-4", tr("Set", "すぐ決める")), ("↵", tr("Set", "決める")), ("esc", tr("Cancel", "やめる"))] }
        if model.focus == .statusName { return [("↵", tr("Save", "保存")), ("esc", tr("Cancel", "やめる"))] }
        if model.focus == .add { return [("↵", tr("To the board", "ボードへ")), ("esc", tr("Clear", "やめる"))] }
        if model.settingsOpen {
            return [("j k", tr("Choose", "選ぶ")), ("i", tr("Add", "足す")), ("↵", tr("Rename", "名前")), ("t", tr("Kind", "種類")),
                    ("J K", tr("Reorder", "並べ替え")), ("⌫⌫", tr("Remove", "消す")), ("esc", tr("Back", "戻る"))]
        }
        if model.detail != nil {
            return [("r", tr("Rename", "名前")), ("i", tr("Details", "説明")), ("d", tr("Due", "期限")), ("p", tr("Priority", "緊急度")), ("⇧R", tr("Repeat", "繰り返し")), ("H L", tr("Column", "列")),
                    ("x", tr("Done", "完了")), ("esc", tr("Back", "戻る"))]
        }
        switch model.selection {
        case .todo: return [("hjkl", tr("Move", "移動")), ("↵", tr("Open", "開く")), ("space", tr("Grab", "つかむ")),
                            ("x", tr("Done", "完了")), ("d", tr("Due", "期限")), ("p", tr("Priority", "緊急度")), ("s", tr("Sort", "並び替え")), ("i", tr("New", "新しく")), ("⌘⌫", tr("Delete", "消す"))]
        case .done: return [("hjkl", tr("Move", "移動")), ("↵", tr("Open", "開く")), ("space", tr("Grab", "つかむ")), ("x", tr("Undo", "戻す"))]
        case .linear: return [("hjkl", tr("Move", "移動")), ("↵", tr("Open", "開く")), ("⌘K", tr("Commands", "コマンド"))]
        case nil: return [("i", tr("New", "新しく")), ("f", tr("Find", "探す")), ("⌘,", tr("Statuses", "ステータス")), ("⌘K", tr("Commands", "コマンド"))]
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

/// Linear-like status marks: an open circle (not started), a half-filled amber one (started), a red
/// check (done). nil: the Linear column.
struct StatusIcon: View {
    let kind: StatusKind?
    var size: CGFloat = 13

    var body: some View {
        switch kind {
        case .todo: Circle().strokeBorder(Look.faint, lineWidth: 1.4).frame(width: size, height: size)
        case .started:
            ZStack {
                Circle().strokeBorder(Look.started, lineWidth: 1.4)
                HalfCircle().fill(Look.started).padding(size * 0.23)
            }
            .frame(width: size, height: size)
        case .done:
            ZStack {
                Circle().fill(Look.accent)
                Image(systemName: "checkmark").font(.system(size: size * 0.55, weight: .bold)).foregroundColor(.white)
            }
            .frame(width: size, height: size)
        case nil: Image(systemName: "square.stack").font(.system(size: size * 0.85)).foregroundColor(Look.faint)
        }
    }
}

func keycap(_ k: String) -> some View {
    Text(k)
        .font(.system(size: 10.5, weight: .regular))
        .foregroundColor(.secondary)
        .padding(.horizontal, 4).frame(minWidth: 17, minHeight: 16)
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.primary.opacity(0.14), lineWidth: 1))
}

func dueText(_ due: Due) -> String {
    due.label(today: Calendar.current.dateComponents([.year, .month, .day], from: Date()))
}

/// "12/14" (this year) or "2025/12/14".
func createdText(_ unix: Int) -> String {
    let d = Date(timeIntervalSince1970: TimeInterval(unix))
    let cal = Calendar.current
    let c = cal.dateComponents([.year, .month, .day], from: d)
    let thisYear = cal.component(.year, from: Date())
    return c.year == thisYear ? "\(c.month ?? 0)/\(c.day ?? 0)" : "\(c.year ?? 0)/\(c.month ?? 0)/\(c.day ?? 0)"
}

/// A small outlined label under a card's title (deadline, details, who added it).
struct Chip: View {
    let icon: String?
    let text: String
    var color: Color = Look.faint
    var border: Color = Look.hairline
    var bold = false

    var body: some View {
        HStack(spacing: 4) {
            if let icon { Image(systemName: icon).font(.system(size: 9.5)) }
            if !text.isEmpty { Text(text).font(.system(size: 11, weight: bold ? .semibold : .regular).monospacedDigit()) }
        }
        .foregroundColor(color)
        .padding(.horizontal, 6).frame(height: 20)
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(border, lineWidth: 1))
    }
}

/// The card look: a raised surface, a hairline border, the accent border when selected.
struct CardBackground: ViewModifier {
    let selected: Bool
    let hover: Bool

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 12).padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            // depth: lighter at the top, a lit top edge, a soft shadow beneath
            .background(
                RoundedRectangle(cornerRadius: Look.cardRadius)
                    .fill(LinearGradient(colors: [Color(white: hover ? 0.145 : 0.125), Look.card], startPoint: .top, endPoint: .bottom))
                    .shadow(color: .black.opacity(0.55), radius: 1, y: 1)
                    .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
            )
            .overlay(RoundedRectangle(cornerRadius: Look.cardRadius)
                .strokeBorder(selected ? AnyShapeStyle(Look.accent)
                                       : AnyShapeStyle(LinearGradient(colors: [Color.white.opacity(hover ? 0.16 : 0.11), Color.white.opacity(0.03)],
                                                                      startPoint: .top, endPoint: .bottom)),
                              lineWidth: selected ? 1.5 : 1))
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
    private var grabbed: Bool { selected && model.grabbing && model.focus == .list }
    private var editingDue: Bool { model.focus == .editDue(todo.id) }
    private var editingText: Bool { model.focus == .editText(todo.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 8) {
                Text("#\(todo.id)").font(.system(size: 11, design: .monospaced)).foregroundColor(Look.faint)
                Spacer()
                if let src = todo.source { Text(src).font(.system(size: 11)).foregroundColor(Look.faint) }
            }
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                StatusIcon(kind: model.status(of: todo).kind, size: 12).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1.5 }
                if editingText {
                    TextField("", text: $model.draft, axis: .vertical)
                        .textFieldStyle(.plain).font(.system(size: 13.5, weight: .regular)).lineLimit(1...4)
                        .focused(field, equals: .editText(todo.id))
                        .onSubmit { model.submitEdit(todo.id) }
                } else {
                    Text(todo.text).font(.system(size: 13.5, weight: .regular))
                        .strikethrough(todo.done, color: Look.faint)
                        .foregroundColor(todo.done ? Look.faint : .primary)
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let n = todo.note, !todo.done {
                Text(n).font(.system(size: 12)).foregroundColor(Look.faint).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true).padding(.leading, 19)
            }
            if editingDue {
                DueEditor(todo: todo, model: model, field: field)
            } else if model.focus == .editPriority(todo.id) {
                PriorityPicker(model: model)
            } else if model.focus == .editRepeat(todo.id) {
                RepeatPicker(model: model)
            } else if (todo.due != nil && !todo.done) || todo.note != nil || todo.priority != 0 || todo.repeatRule != nil {
                HStack(spacing: 6) {
                    if todo.priority != 0 { PriorityChip(priority: todo.priority) }
                    if let r = repeatTitle(todo.repeatRule) { Chip(icon: "repeat", text: r) }
                    if let due = todo.due, !todo.done {
                        Chip(icon: "calendar", text: dueText(due),
                             color: todo.dueState == .overdue ? Look.accent : todo.dueState == .today ? .primary : Look.faint,
                             border: todo.dueState == .overdue ? Look.accent.opacity(0.6) : Look.hairline,
                             bold: todo.dueState == .overdue)
                    }
                    if todo.note != nil { Chip(icon: "text.alignleft", text: "") }
                }
            }
            if let c = todo.created {
                Text(tr("Created \(createdText(c))", "作成 \(createdText(c))")).font(.system(size: 11)).foregroundColor(Look.faint.opacity(0.8))
            }
            if model.pendingDelete == todo.id {
                Text(tr("⌫ (or ⌘⌫) again to delete · esc keeps it", "もう一度 ⌫（か ⌘⌫）で消す・esc でやめる")).font(.system(size: 11.5)).foregroundColor(Look.accent)
            }
        }
        .modifier(CardBackground(selected: selected, hover: hover))
        // grabbed: it floats — a little larger, a little higher, a faint red glow beneath
        .scaleEffect(grabbed ? 1.02 : 1)
        .offset(y: grabbed ? -3 : 0)
        .shadow(color: Look.accent.opacity(grabbed ? 0.45 : 0), radius: grabbed ? 22 : 0, y: grabbed ? 10 : 0)
        .zIndex(grabbed ? 1 : 0)
        .animation(.spring(response: 0.22, dampingFraction: 0.7), value: grabbed)
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { model.selection = item; model.openDetail(todo.id) }
        .onTapGesture { model.selection = item }
        .contextMenu {
            Button(tr("Open  ↵", "開く  ↵")) { model.selection = item; model.openDetail(todo.id) }
            if !todo.done {
                Button(tr("Set Deadline…  d", "期限…  d")) { model.startDue(todo.id) }
                Button(tr("Finish  x", "完了  x")) { model.finish(todo.id) }
            }
            Button(tr("Delete", "消す")) { model.change(["rm", String(todo.id)]) }
        }
    }
}

/// A button in the top bar: an icon and a short label, with its key in the tooltip.
struct ToolbarButton: View {
    let icon: String
    let label: String
    let key: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 11.5, weight: .regular))
                Text(label).font(.system(size: 12))
            }
            .foregroundColor(hover ? .primary : Look.faint)
            .padding(.horizontal, 8).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(hover ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("\(label)  \(key)")
    }
}

/// Linear's priority marks: a red square with "!" for urgent, three bars filled 3 / 2 / 1 for high /
/// medium / low, a dashed line for none.
struct PriorityIcon: View {
    let priority: Int
    var size: CGFloat = 12

    var body: some View {
        if priority == 1 {
            ZStack {
                RoundedRectangle(cornerRadius: 3).fill(Look.accent)
                Text("!").font(.system(size: size * 0.75, weight: .heavy)).foregroundColor(.white)
            }
            .frame(width: size, height: size)
        } else if priority == 0 {
            HStack(spacing: 1.5) {
                ForEach(0..<3, id: \.self) { _ in Capsule().fill(Look.faint.opacity(0.6)).frame(width: 2.5, height: 1.5) }
            }
            .frame(width: size, height: size)
        } else {
            let filled = 5 - priority   // high 3, medium 2, low 1
            HStack(alignment: .bottom, spacing: 1.5) {
                ForEach(0..<3, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 0.8)
                        .fill(i < filled ? Color.primary.opacity(0.85) : Color.primary.opacity(0.22))
                        .frame(width: 2.6, height: size * (0.42 + 0.29 * CGFloat(i)))
                }
            }
            .frame(width: size, height: size, alignment: .bottom)
        }
    }
}

struct PriorityChip: View {
    let priority: Int

    var body: some View {
        PriorityIcon(priority: priority, size: 11)
            .padding(.horizontal, 5).frame(height: 20)
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(priority == 1 ? Look.accent.opacity(0.6) : Look.hairline, lineWidth: 1))
            .help(priorityName(priority))
    }
}

/// The current tutorial step, above the board: what to do, with its keys.
struct TutorialBanner: View {
    let step: TutorialStep
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 12) {
            Text(tr("Tutorial", "チュートリアル")).font(.system(size: 11, weight: .medium)).foregroundColor(Look.accent)
            Text(step.progress).font(.system(size: 11).monospacedDigit()).foregroundColor(Look.faint)
            Text(step.keys).font(.system(size: 12, weight: .medium, design: .rounded))
                .padding(.horizontal, 7).frame(minWidth: 26, minHeight: 22)
                .background(RoundedRectangle(cornerRadius: 5).fill(Look.accent))
                .foregroundColor(.white)
            Text(step.text).font(.system(size: 13.5)).lineLimit(2)
            Spacer(minLength: 8)
            if step != .end {
                Button(tr("Skip", "とばす")) { model.nextTutorialStep() }.buttonStyle(.plain)
                    .font(.system(size: 12)).foregroundColor(Look.faint)
            }
            Button(step == .end ? tr("Finish", "終える") : tr("Quit", "やめる")) { model.endTutorial() }.buttonStyle(.plain)
                .font(.system(size: 12)).foregroundColor(step == .end ? Look.accent : Look.faint)
        }
        .padding(.horizontal, 20).frame(height: 48)
        .background(Look.accent.opacity(0.10))
        .overlay(alignment: .bottom) { Rectangle().fill(Look.accent.opacity(0.35)).frame(height: 1) }
        .animation(.easeOut(duration: 0.2), value: step)
    }
}

/// ?: every key in four groups, with the first steps on top.
struct HelpView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(tr("Everything works from the keyboard", "操作はすべてキーボードで"))
                    .font(.system(size: 17, weight: .medium))
                Text(tr("Tap ⌘⇧ (or ⌃⇧T) anywhere to open this window, and Esc to put it away. Press i to write a card; \"@tomorrow 9:00\" at the end sets a deadline.",
                        "どこからでも ⌘⇧（または ⌃⇧T）でこの窓が開き、Esc でしまえます。i でカードを書き、最後に「@明日 9時」と書くと期限になります。"))
                    .font(.system(size: 12.5)).foregroundColor(.secondary).lineLimit(2)
            }
            HStack(alignment: .top, spacing: 28) {
                ForEach(Array(helpSections.enumerated()), id: \.offset) { _, sec in
                    VStack(alignment: .leading, spacing: 9) {
                        Text(sec.title).font(.system(size: 10.5, weight: .medium)).foregroundColor(Look.accent)
                        ForEach(Array(sec.keys.enumerated()), id: \.offset) { _, k in
                            HStack(spacing: 10) {
                                Text(k.0).font(.system(size: 11.5, weight: .regular, design: .rounded))
                                    .padding(.horizontal, 6).frame(minWidth: 26, minHeight: 21)
                                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.07)))
                                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.primary.opacity(0.12)))
                                    .frame(width: 70, alignment: .leading)
                                Text(k.1).font(.system(size: 12.5)).lineLimit(1)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Text(tr("Claude Code can add cards too: ⌘K → Copy instructions for Claude Code, and paste them into CLAUDE.md.",
                    "Claude Code からも足せます：⌘K →「Claude Code 向けの指示をコピー」を CLAUDE.md に貼ってください。"))
                .font(.system(size: 12)).foregroundColor(Look.faint)
        }
        .padding(.horizontal, 28).padding(.vertical, 24)
    }
}

/// r: なし・毎日・平日・毎週・毎月, picked with h / l and Enter (or 1–5).
struct RepeatPicker: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(repeatPresets.enumerated()), id: \.offset) { i, p in
                let on = model.repeatChoice == i
                Text(p.label).font(.system(size: 11.5, weight: on ? .semibold : .regular)).lineLimit(1).fixedSize()
                    .foregroundColor(on ? .white : .primary)
                    .padding(.horizontal, 7).frame(height: 22)
                    .background(RoundedRectangle(cornerRadius: 5).fill(on ? Look.accent : Color.primary.opacity(0.05)))
                    .fixedSize()
                    .animation(.easeOut(duration: 0.12), value: on)
                    .onTapGesture {
                        if case .editRepeat(let id) = model.focus { model.setRepeat(id, p.value) }
                    }
            }
        }
    }
}

/// p: 緊急・高・中・低・なし, picked with h / l and Enter (or 1–4, 0).
struct PriorityPicker: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(priorityPresets.enumerated()), id: \.offset) { i, p in
                let on = model.priorityChoice == i
                HStack(spacing: 5) {
                    PriorityIcon(priority: p.value, size: 10)
                    Text(p.label).font(.system(size: 11.5, weight: on ? .semibold : .regular)).lineLimit(1).fixedSize()
                }
                .foregroundColor(on ? .white : .primary)
                .padding(.horizontal, 6).frame(height: 22)
                .fixedSize()
                .background(RoundedRectangle(cornerRadius: 5).fill(on ? Look.accent : Color.primary.opacity(0.05)))
                .animation(.easeOut(duration: 0.12), value: on)
                .onTapGesture {
                    if case .editPriority(let id) = model.focus { model.setPriority(id, p.value) }
                }
            }
        }
    }
}

/// The deadline editor: h / l pick 今日・明日・+3d・+1w・なし while nothing is typed; or type a date.
struct DueEditor: View {
    let todo: Todo
    @ObservedObject var model: AppModel
    var field: FocusState<Focus?>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(todo.dueKey.map { k in
                          let now = k.replacingOccurrences(of: "T", with: " ")
                          return tr("Now \(now) · h l to pick, or type 12/20 15:00", "今 \(now)・h l で選ぶ／書くなら 12/20 15:00")
                      } ?? tr("h l to pick, or type 12/20 15:00", "h l で選ぶ／書くなら 12/20 15:00、金曜"),
                      text: $model.draft)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .padding(.horizontal, 8).frame(height: 24)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Look.accent, lineWidth: 1))
                .focused(field, equals: .editDue(todo.id))
                .onSubmit { model.submitDue(todo.id, model.draft) }
            HStack(spacing: 4) {
                ForEach(Array(duePresets.enumerated()), id: \.offset) { i, p in
                    let on = model.draft.isEmpty && model.dueChoice == i
                    Button(p.label) { model.submitDue(todo.id, p.when) }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: on ? .semibold : .regular))
                        .foregroundColor(on ? .white : .primary)
                        .padding(.horizontal, 7).frame(height: 20)
                        .background(RoundedRectangle(cornerRadius: 4).fill(on ? Look.accent : Color.clear))
                        .animation(.easeOut(duration: 0.12), value: on)
                }
            }
        }
    }
}

/// One to-do, opened with Enter: the title and the details on the left, its properties on the right.
struct DetailView: View {
    let todo: Todo
    @ObservedObject var model: AppModel
    var field: FocusState<Focus?>.Binding

    private var editingText: Bool { model.focus == .editText(todo.id) }
    private var editingNote: Bool { model.focus == .editNote(todo.id) }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 6) {
                        Text(tr("Board", "ボード")).foregroundColor(Look.faint)
                        Image(systemName: "chevron.right").font(.system(size: 9)).foregroundColor(Look.faint)
                        Text("#\(todo.id)").foregroundColor(Look.faint).font(.system(size: 12, design: .monospaced))
                    }
                    .font(.system(size: 12))
                    if editingText {
                        TextField("", text: $model.draft, axis: .vertical)
                            .textFieldStyle(.plain).font(.system(size: 22, weight: .medium)).lineLimit(1...4)
                            .focused(field, equals: .editText(todo.id))
                            .onSubmit { model.submitEdit(todo.id) }
                    } else {
                        Text(todo.text).font(.system(size: 22, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                            .onTapGesture { model.startEdit(todo.id) }
                    }
                    if editingNote {
                        TextEditor(text: $model.draft)
                            .font(.system(size: 14))
                            .scrollContentBackground(.hidden)
                            .focused(field, equals: .editNote(todo.id))
                            .frame(minHeight: 240)
                            .padding(8)
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Look.accent.opacity(0.7), lineWidth: 1))
                    } else if let n = todo.note {
                        Text(n).font(.system(size: 14)).lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .onTapGesture { model.startNote(todo.id) }
                    } else {
                        Text(tr("Add details…  (i)", "説明を書く…（i）")).font(.system(size: 14)).foregroundColor(Look.faint)
                            .onTapGesture { model.startNote(todo.id) }
                    }
                    if model.pendingDelete == todo.id {
                        Text(tr("⌫ again to delete", "もう一度 ⌫ で消す")).font(.system(size: 12)).foregroundColor(Look.accent)
                    }
                    if let e = model.lastError { Text(e).font(.system(size: 12)).foregroundColor(.red) }
                }
                .padding(.horizontal, 36).padding(.vertical, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Rectangle().fill(Look.hairline).frame(width: 1)
            properties.frame(width: 260)
        }
    }

    private var properties: some View {
        let st = model.status(of: todo)
        return VStack(alignment: .leading, spacing: 14) {
            row(tr("Status", "状態"), keyHint: "H L") {
                HStack(spacing: 7) {
                    StatusIcon(kind: st.kind, size: 12)
                    Text(st.title).font(.system(size: 13))
                }
            }
            row(tr("Due", "期限"), keyHint: "d") {
                if model.focus == .editDue(todo.id) {
                    DueEditor(todo: todo, model: model, field: field)
                } else if let due = todo.due {
                    Text(dueText(due)).font(.system(size: 13).monospacedDigit())
                        .foregroundColor(todo.dueState == .overdue && !todo.done ? Look.accent : .primary)
                } else {
                    Text(tr("None", "なし")).font(.system(size: 13)).foregroundColor(Look.faint)
                }
            }
            row(tr("Priority", "緊急度"), keyHint: "p") {
                if model.focus == .editPriority(todo.id) {
                    PriorityPicker(model: model)
                } else {
                    HStack(spacing: 7) {
                        PriorityIcon(priority: todo.priority)
                        Text(priorityName(todo.priority)).font(.system(size: 13))
                            .foregroundColor(todo.priority == 0 ? Look.faint : todo.priority == 1 ? Look.accent : .primary)
                    }
                }
            }
            row(tr("Repeat", "繰り返し"), keyHint: "⇧R") {
                if model.focus == .editRepeat(todo.id) {
                    RepeatPicker(model: model)
                } else if let r = repeatTitle(todo.repeatRule) {
                    HStack(spacing: 6) {
                        Image(systemName: "repeat").font(.system(size: 11)).foregroundColor(Look.faint)
                        Text(r).font(.system(size: 13))
                    }
                } else {
                    Text(tr("None", "なし")).font(.system(size: 13)).foregroundColor(Look.faint)
                }
            }
            if let src = todo.source {
                row(tr("Added by", "足した人"), keyHint: nil) { Text(src).font(.system(size: 13)) }
            }
            if let c = todo.created {
                row(tr("Created", "作成"), keyHint: nil) { Text(createdText(c)).font(.system(size: 13).monospacedDigit()) }
            }
            if let d = todo.doneAt, todo.done {
                row(tr("Finished", "完了"), keyHint: nil) { Text(createdText(d)).font(.system(size: 13).monospacedDigit()) }
            }
            Spacer()
        }
        .padding(20)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.white.opacity(0.015))
    }

    private func row<V: View>(_ label: String, keyHint: String?, @ViewBuilder _ value: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label).font(.system(size: 11.5)).foregroundColor(Look.faint)
                Spacer()
                if let k = keyHint { keycap(k) }
            }
            value()
        }
    }
}

/// ⌘, (or "Statuses" in the top bar): the board's columns. Add, rename, change what they mean,
/// reorder, remove — by keyboard (n, Enter, t, J/K, ⌫⌫) or with the mouse.
struct ColumnSettings: View {
    @ObservedObject var model: AppModel
    var field: FocusState<Focus?>.Binding

    var body: some View {
        let all = model.snapshot.statuses
        let counts = Dictionary(grouping: model.snapshot.todos) { model.status(of: $0).id }.mapValues(\.count)
        return ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(tr("Statuses", "ステータスの設定")).font(.system(size: 18, weight: .medium))
                    Spacer()
                    Button { model.startAddingStatus() } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "plus").font(.system(size: 11, weight: .medium))
                            Text(tr("Add a status", "ステータスを足す")).font(.system(size: 12.5, weight: .regular))
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 10).frame(height: 28)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Look.accent))
                    }
                    .buttonStyle(.plain)
                    .help(tr("Add a status  n", "ステータスを足す  n"))
                }
                .padding(.horizontal, 20).padding(.top, 18)
                Text(tr("Each status is a column on the board. Its kind decides what a card in it means: not started, started, or done (finished).",
                        "ステータスはボードの列です。種類で意味が決まります（未着手・進行中・完了）。完了のステータスに入れたカードは終えたものになります。"))
                    .font(.system(size: 12)).foregroundColor(Look.faint).padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 12)
                ForEach(Array(all.enumerated()), id: \.offset) { i, st in
                    StatusRow(model: model, field: field, index: i, status: st, count: counts[st.id] ?? 0, total: all.count)
                }
                if model.focus == .statusName && model.addingStatus {
                    HStack(spacing: 12) {
                        Text("+").font(.system(size: 13)).foregroundColor(Look.accent).frame(width: 16)
                        StatusIcon(kind: .started, size: 13)
                        TextField(tr("New status name (e.g. Review)", "新しいステータスの名前（例: レビュー待ち）"), text: $model.draft)
                            .textFieldStyle(.plain).font(.system(size: 14))
                            .focused(field, equals: .statusName)
                            .onSubmit(model.submitStatusName)
                        Button(tr("Add", "足す")) { model.submitStatusName() }.buttonStyle(.plain)
                            .font(.system(size: 12.5, weight: .regular)).foregroundColor(Look.accent)
                        Button(tr("Cancel", "やめる")) { model.focus = .list }.buttonStyle(.plain)
                            .font(.system(size: 12.5)).foregroundColor(Look.faint)
                    }
                    .padding(.horizontal, 10).frame(height: 40)
                    .background(RoundedRectangle(cornerRadius: 6).strokeBorder(Look.accent.opacity(0.6), lineWidth: 1))
                    .padding(.horizontal, 10)
                }
                if let e = model.lastError { Text(e).font(.system(size: 12)).foregroundColor(.red).padding(.horizontal, 20).padding(.top, 8) }
            }
            .padding(.bottom, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// One status in the settings: name (double-click to rename), kind (a menu), card count, and on hover
/// ↑ ↓ and remove.
struct StatusRow: View {
    @ObservedObject var model: AppModel
    var field: FocusState<Focus?>.Binding
    let index: Int
    let status: BoardStatus
    let count: Int
    let total: Int
    @State private var hover = false

    private var on: Bool { index == model.settingsIndex }
    private var renaming: Bool { on && model.focus == .statusName && !model.addingStatus }

    var body: some View {
        HStack(spacing: 12) {
            Text("\(index + 1)").font(.system(size: 11.5).monospacedDigit()).foregroundColor(Look.faint).frame(width: 16)
            StatusIcon(kind: status.kind, size: 13)
            if renaming {
                TextField("", text: $model.draft).textFieldStyle(.plain).font(.system(size: 14))
                    .focused(field, equals: .statusName)
                    .onSubmit(model.submitStatusName)
                Button(tr("Save", "保存")) { model.submitStatusName() }.buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .regular)).foregroundColor(Look.accent)
            } else {
                Text(status.title).font(.system(size: 14))
                    .onTapGesture(count: 2) { model.settingsIndex = index; model.startRenamingStatus() }
                if hover || on {
                    Button { model.settingsIndex = index; model.startRenamingStatus() } label: {
                        Image(systemName: "pencil").font(.system(size: 11))
                    }
                    .buttonStyle(.plain).foregroundColor(Look.faint).help(tr("Rename  ↵", "名前を変える  ↵"))
                }
            }
            Spacer()
            if model.pendingStatusDelete == status.id {
                Text(tr("Remove? (cards move to a status of the same kind)", "消しますか？（カードは同じ種類のステータスへ）"))
                    .font(.system(size: 11.5)).foregroundColor(Look.accent)
                Button(tr("Remove", "消す")) { model.removeStatus(status) }.buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium)).foregroundColor(Look.accent)
                Button(tr("Keep", "やめる")) { model.pendingStatusDelete = nil }.buttonStyle(.plain)
                    .font(.system(size: 12)).foregroundColor(Look.faint)
            } else if hover || on {
                HStack(spacing: 10) {
                    Button { model.moveStatus(status, to: index - 1) } label: { Image(systemName: "arrow.up") }
                        .disabled(index == 0).help(tr("Move up  K", "上へ  K"))
                    Button { model.moveStatus(status, to: index + 1) } label: { Image(systemName: "arrow.down") }
                        .disabled(index == total - 1).help(tr("Move down  J", "下へ  J"))
                    Button { model.settingsIndex = index; model.pendingStatusDelete = status.id } label: { Image(systemName: "trash") }
                        .help(tr("Remove  ⌫⌫", "消す  ⌫⌫"))
                }
                .buttonStyle(.plain).font(.system(size: 11.5)).foregroundColor(Look.faint)
            }
            Text(tr("\(count) cards", "\(count) 枚")).font(.system(size: 12)).foregroundColor(Look.faint).frame(width: 52, alignment: .trailing)
            Menu {
                ForEach(StatusKind.allCases, id: \.self) { k in
                    Button { model.setStatusKind(status, k) } label: {
                        if k == status.kind { Label(k.title, systemImage: "checkmark") } else { Text(k.title) }
                    }
                }
            } label: {
                Text(status.kind.title).font(.system(size: 12))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .tint(status.kind == .started ? Look.started : status.kind == .done ? Look.accent : Color.secondary)
            .help(tr("Kind  t", "種類  t"))
        }
        .padding(.horizontal, 10).frame(height: 40)
        .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.primary.opacity(0.07) : hover ? Color.primary.opacity(0.04) : .clear))
        .overlay(alignment: .leading) {
            if on { Capsule().fill(Look.accent).frame(width: 2.5).padding(.vertical, 10) }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { model.settingsIndex = index }
        .padding(.horizontal, 10)
    }
}

struct LinearCard: View {
    let issue: LinearIssue
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(issue.identifier).font(.system(size: 11, design: .monospaced)).foregroundColor(Look.faint)
                Spacer()
                Text(issue.stateName).font(.system(size: 11))
                    .foregroundColor(issue.stateType == "started" ? Look.started : Look.faint)
            }
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                StatusIcon(kind: issue.stateType == "started" ? .started : .todo, size: 12)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1.5 }
                Text(issue.title).font(.system(size: 13.5, weight: .regular)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            if let d = issue.dueDate, let due = Due(d) {
                Chip(icon: "calendar", text: dueText(due))
            }
        }
        .modifier(CardBackground(selected: selected, hover: hover))
        .onHover { hover = $0 }
        .onTapGesture(perform: action)
        .help(tr("Open in Linear (↵)", "Linear で開く（↵）"))
    }
}
