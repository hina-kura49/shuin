// The parts of TodoBar.app that need only Foundation, so app/test.sh can test them without AppKit:
// language, the to-dos as read from `todobar json`, the menu bar text and how deadlines are shown.
import Foundation

/// The language of the app's own text.
enum Lang: Equatable {
    case en, ja

    /// Japanese when the Mac's first preferred language is Japanese, English otherwise.
    static func from(preferredLanguages: [String]) -> Lang {
        (preferredLanguages.first ?? "").lowercased().hasPrefix("ja") ? .ja : .en
    }

    static var current: Lang { from(preferredLanguages: Locale.preferredLanguages) }

    func pick(_ en: String, _ ja: String) -> String {
        self == .ja ? ja : en
    }
}

let lang = Lang.current

/// The English or Japanese text, depending on the Mac's language.
func tr(_ en: String, _ ja: String) -> String { lang.pick(en, ja) }

enum DueState: String {
    case overdue, today, soon, later
}

/// A deadline as stored by the CLI: a local date, and maybe a time ("2026-12-20" or "2026-12-20T15:00").
struct Due: Equatable {
    let year: Int, month: Int, day: Int
    let hour: Int?, minute: Int?

    init?(_ key: String) {
        let parts = key.split(separator: "T").map(String.init)
        let ymd = parts.first?.split(separator: "-").compactMap { Int($0) } ?? []
        guard ymd.count == 3 else { return nil }
        (year, month, day) = (ymd[0], ymd[1], ymd[2])
        if parts.count == 2 {
            let hm = parts[1].split(separator: ":").compactMap { Int($0) }
            guard hm.count == 2 else { return nil }
            (hour, minute) = (hm[0], hm[1])
        } else {
            (hour, minute) = (nil, nil)
        }
    }

    /// "Today 15:00", "Tomorrow", "Fri 12/18", "12/24 9:00", "2027/1/5": short, for a row in the list.
    func label(today: DateComponents, calendar: Calendar = .current) -> String {
        let time = hour.map { h in String(format: "%d:%02d", h, minute ?? 0) }
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              let start = calendar.date(from: DateComponents(year: today.year, month: today.month, day: today.day)),
              let days = calendar.dateComponents([.day], from: start, to: date).day
        else { return "" }
        var day: String
        switch days {
        case 0: day = tr("Today", "今日")
        case 1: day = tr("Tomorrow", "明日")
        case -1: day = tr("Yesterday", "昨日")
        case 2...6:
            let wd = calendar.component(.weekday, from: date) - 1
            let names = lang == .ja ? ["日", "月", "火", "水", "木", "金", "土"] : ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
            day = lang == .ja ? "\(names[wd])曜" : names[wd]
        default:
            day = year == today.year ? "\(month)/\(self.day)" : "\(year)/\(month)/\(self.day)"
        }
        return [day, time].compactMap { $0 }.joined(separator: " ")
    }
}

/// One to-do as the app sees it (from `todobar json`).
struct Todo: Equatable, Identifiable {
    let id: Int
    let text: String
    let done: Bool
    let doing: Bool
    let doneAt: Int?
    let source: String?
    let dueKey: String?
    let dueState: DueState?

    init(id: Int, text: String, done: Bool = false, doing: Bool = false, doneAt: Int? = nil, source: String? = nil,
         dueKey: String? = nil, dueState: DueState? = nil) {
        self.id = id
        self.text = text
        self.done = done
        self.doing = doing
        self.doneAt = doneAt
        self.source = source
        self.dueKey = dueKey
        self.dueState = dueState
    }

    init?(_ obj: [String: Any]) {
        guard let id = obj["id"] as? Int, let text = obj["text"] as? String else { return nil }
        self.init(id: id, text: text, done: (obj["done"] as? Bool) ?? false, doing: (obj["doing"] as? Bool) ?? false,
                  doneAt: obj["done_at"] as? Int,
                  source: obj["source"] as? String, dueKey: obj["due"] as? String,
                  dueState: (obj["due_state"] as? String).flatMap(DueState.init(rawValue:)))
    }

    var due: Due? { dueKey.flatMap(Due.init) }
}

/// What `todobar json` prints, parsed.
struct Snapshot: Equatable {
    var bar: String
    var todos: [Todo]
    var overdue = 0
    var dueToday = 0

    static func parse(_ json: String) -> Snapshot? {
        guard let data = json.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let bar = obj["bar"] as? String
        else { return nil }
        let todos = ((obj["todos"] as? [[String: Any]]) ?? []).compactMap(Todo.init)
        return Snapshot(bar: bar, todos: todos, overdue: (obj["overdue"] as? Int) ?? 0,
                        dueToday: (obj["today"] as? Int) ?? 0)
    }

    var open: [Todo] { todos.filter { !$0.done } }

    /// The most recently finished ones first, at most `limit`.
    func recentlyDone(limit: Int) -> [Todo] {
        Array(todos.filter(\.done).sorted { ($0.doneAt ?? 0) > ($1.doneAt ?? 0) }.prefix(limit))
    }
}

/// What the menu bar shows, besides the count. Saved in UserDefaults.
struct BarOptions: Equatable {
    var showOverdue = true
    var showToday = false
    var showNext = false
    var showLinear = false

    static let keys = (overdue: "barShowOverdue", today: "barShowToday", next: "showNextInBar", linear: "barShowLinear")

    static func load(_ d: UserDefaults) -> BarOptions {
        BarOptions(showOverdue: d.object(forKey: keys.overdue) as? Bool ?? true,
                   showToday: d.bool(forKey: keys.today),
                   showNext: d.bool(forKey: keys.next),
                   showLinear: d.bool(forKey: keys.linear))
    }

    func save(_ d: UserDefaults) {
        d.set(showOverdue, forKey: Self.keys.overdue)
        d.set(showToday, forKey: Self.keys.today)
        d.set(showNext, forKey: Self.keys.next)
        d.set(showLinear, forKey: Self.keys.linear)
    }
}

/// The longest text the bar shows for the next to-do, in characters.
let barNextMax = 20

/// The menu bar text, for example "☐ 3", "☐ 3 !1", "☐ 3 · Review the PR", "☐ 3 · L 4".
func barTitle(_ s: Snapshot, _ o: BarOptions, linearCount: Int?) -> String {
    let open = s.open
    var parts = [open.isEmpty ? "☑" : "☐ \(open.count)"]
    if o.showOverdue && s.overdue > 0 { parts[0] += " !\(s.overdue)" }
    if o.showToday && s.dueToday > 0 { parts[0] += " ⏰\(s.dueToday)" }
    if o.showNext, let next = open.first {
        let t = next.text.count > barNextMax ? String(next.text.prefix(barNextMax - 1)) + "…" : next.text
        parts.append(t)
    }
    if o.showLinear, let n = linearCount { parts.append("L \(n)") }
    return parts.joined(separator: " · ")
}

/// The text to paste into CLAUDE.md so Claude Code adds to the list.
func claudeInstructions(cliPath: String) -> String {
    tr("""
    ## To-do list (todobar)
    My to-do list is shown in the macOS menu bar. Use this command to keep it current:
    - Add: `\(cliPath) add --from claude "what to do"` (`--top` to make it the next one, `--due "12/20 15:00"` for a deadline)
    - See: `\(cliPath) list`
    - Finish: `\(cliPath) done ID`
    - Deadline: `\(cliPath) due ID "tomorrow 9:00"` (`none` to remove)
    When you find something I should do later (a follow-up, a check, something waiting on me), add it.
    Keep each item short, one line, and say what to do. Add a deadline only when there is a real one.
    """, """
    ## ToDo（todobar）
    私の ToDo は Mac のメニューバーに出ています。次のコマンドで更新してください。
    - 足す: `\(cliPath) add --from claude "やること"`（次にやるものは `--top`、期限は `--due "12/20 15:00"`）
    - 見る: `\(cliPath) list`
    - 終える: `\(cliPath) done 番号`
    - 期限: `\(cliPath) due 番号 "明日 9:00"`（外すときは `none`）
    作業の中で、あとで私がやること（続きの作業・確認・私の返事待ちのもの）が出てきたら足してください。
    1 件は短く 1 行で、何をするかが分かるように書いてください。期限は本当にあるときだけ付けてください。
    """)
}

// MARK: - Board and keyboard

/// One card the keyboard can select. To-do and In progress cards are both `.todo`.
enum NavItem: Hashable {
    case todo(Int), done(Int), linear(String)
}

/// The board's columns, left to right.
enum BoardColumn: Int, CaseIterable {
    case todo, doing, done, linear

    var title: String {
        switch self {
        case .todo: return tr("To do", "やること")
        case .doing: return tr("In progress", "進行中")
        case .done: return tr("Done", "終えたもの")
        case .linear: return "Linear"
        }
    }
}

/// The cards of each column (always four; Linear is empty unless connected).
func boardColumns(_ s: Snapshot, doneLimit: Int, linear: [String]) -> [[NavItem]] {
    let open = s.open
    return [
        open.filter { !$0.doing }.map { .todo($0.id) },
        open.filter(\.doing).map { .todo($0.id) },
        s.recentlyDone(limit: doneLimit).map { .done($0.id) },
        linear.map { .linear($0) },
    ]
}

/// (column, row) of a card.
func gridPosition(_ sel: NavItem?, in cols: [[NavItem]]) -> (Int, Int)? {
    guard let sel else { return nil }
    for (c, col) in cols.enumerated() {
        if let r = col.firstIndex(of: sel) { return (c, r) }
    }
    return nil
}

/// j/k move inside a column (stopping at the ends); h/l go to the nearest column with cards,
/// keeping the row when it can. With nothing selected, the first card on the board.
func gridMoved(_ sel: NavItem?, in cols: [[NavItem]], dx: Int, dy: Int) -> NavItem? {
    guard let (c, r) = gridPosition(sel, in: cols) else { return cols.first { !$0.isEmpty }?.first }
    if dx == 0 {
        return cols[c][min(max(r + dy, 0), cols[c].count - 1)]
    }
    var n = c + dx
    while cols.indices.contains(n) {
        if !cols[n].isEmpty { return cols[n][min(r, cols[n].count - 1)] }
        n += dx
    }
    return sel
}

/// After the board changed: the same card if it is still there; else the card now at its old place in
/// its column; else the first card of the nearest column that has any.
func gridReselected(_ sel: NavItem?, old: [[NavItem]], new: [[NavItem]]) -> NavItem? {
    guard let sel else { return nil }
    if gridPosition(sel, in: new) != nil { return sel }
    guard let (c, r) = gridPosition(sel, in: old) else { return new.first { !$0.isEmpty }?.first }
    if new.indices.contains(c), !new[c].isEmpty { return new[c][min(r, new[c].count - 1)] }
    for d in 1..<max(new.count, 1) {
        for n in [c - d, c + d] where new.indices.contains(n) && !new[n].isEmpty { return new[n][0] }
    }
    return nil
}

/// What moving a card one column left (-1) or right (+1) does, as a CLI command.
/// To do ⇄ In progress ⇄ Done. Linear cards do not move.
func moveCardCommand(from column: BoardColumn, dir: Int, id: Int) -> [String]? {
    switch (column, dir) {
    case (.todo, 1): return ["start", String(id)]
    case (.doing, -1): return ["stop", String(id)]
    case (.doing, 1): return ["done", String(id)]
    case (.done, -1): return ["start", String(id)]
    default: return nil
    }
}

/// The card to swap places with when the grabbed card moves up (-1) or down (+1) in its column.
/// Only To do and In progress cards are reordered (Done is in the order they were finished).
func swapNeighbor(_ sel: NavItem?, in cols: [[NavItem]], dir: Int) -> (Int, Int)? {
    guard let (c, r) = gridPosition(sel, in: cols), c <= BoardColumn.doing.rawValue,
          case .todo(let id) = cols[c][r], cols[c].indices.contains(r + dir),
          case .todo(let other) = cols[c][r + dir]
    else { return nil }
    return (id, other)
}

/// Grabbing a card with Space. Hold Space and press h/j/k/l to carry it, let go to drop it; or tap
/// Space to pick it up, move it, and tap Space again (or Enter / Esc) to put it down.
struct Grab: Equatable {
    private(set) var active = false
    private var held = false
    private var moved = false

    mutating func spaceDown(canGrab: Bool) {
        if active && !held {
            self = Grab()            // tapped again: put it down
        } else if !active && canGrab {
            active = true
            held = true
            moved = false
        }
    }

    mutating func spaceUp() {
        guard held else { return }
        held = false
        if moved { self = Grab() }   // carried while holding: let go drops it
    }

    mutating func didMove() { if active { moved = true } }
    mutating func drop() { self = Grab() }
}

/// What a key does on the board (when no text field is being typed in).
enum ListKey: Equatable {
    case down, up, left, right, first, last, moveLeft, moveRight, moveUp, moveDown
    case activate, finish, dueDate, edit, top, delete, new, find, palette, refresh
}

/// Key codes that do not come as characters.
enum KeyCode {
    static let enter: UInt16 = 36, tab: UInt16 = 48, space: UInt16 = 49, delete: UInt16 = 51, escape: UInt16 = 53
    static let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126
}

func listKey(chars: String, keyCode: UInt16) -> ListKey? {
    switch keyCode {
    case KeyCode.down: return .down
    case KeyCode.up: return .up
    case KeyCode.left: return .left
    case KeyCode.right: return .right
    case KeyCode.enter: return .activate
    case KeyCode.delete: return .delete
    default: break
    }
    switch chars {
    case "j": return .down
    case "k": return .up
    case "h": return .left
    case "l": return .right
    case "H": return .moveLeft
    case "L": return .moveRight
    case "J": return .moveDown
    case "K": return .moveUp
    case "g": return .first
    case "G": return .last
    case "x": return .finish
    case "d": return .dueDate
    case "e": return .edit
    case "t": return .top
    case "n", "a": return .new
    case "f", "/": return .find
    case ":": return .palette
    case "r": return .refresh
    default: return nil
    }
}

/// Where the keyboard is: the list (h/j/k/l work), the input at the top, or a row being edited.
/// Tab switches between the input and the list.
enum Focus: Hashable {
    /// `.add` is the input at the top (find); `.newCard(column)` is a new card being written in a column.
    case list, add, editText(Int), editDue(Int), newCard(Int)

    func tabbed(back: Bool) -> Focus {
        self == .add ? .list : .add
    }
}

/// The choices under the deadline editor, picked with h / l (while nothing is typed) and Enter.
let duePresets: [(label: String, when: String)] = [
    (tr("Today", "今日"), "today"), (tr("Tomorrow", "明日"), "tomorrow"), ("+3d", "+3d"), ("+1w", "+1w"),
    (tr("None", "なし"), "none"),
]

/// h / l in the deadline editor: move between the choices, stopping at the ends.
func duePresetMoved(_ i: Int, by d: Int) -> Int {
    min(max(i + d, 0), duePresets.count - 1)
}

/// n makes a new card in the column you are on. To do and In progress keep it there; anywhere else
/// (Done, Linear) it goes to To do.
func newCardColumn(_ current: BoardColumn?) -> BoardColumn {
    current == .doing ? .doing : .todo
}

/// The id in the CLI's answer to `add` ("added #12: …").
func addedID(_ output: String) -> Int? {
    guard let r = output.range(of: #"#(\d+)"#, options: .regularExpression) else { return nil }
    return Int(output[r].dropFirst())
}

/// "Buy milk @tomorrow 9:00" → ("Buy milk", "tomorrow 9:00"). The deadline is what follows the last " @".
func splitDue(_ input: String) -> (text: String, due: String?) {
    let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let r = s.range(of: " @", options: .backwards) else { return (s, nil) }
    let due = s[r.upperBound...].trimmingCharacters(in: .whitespaces)
    let text = s[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
    guard !due.isEmpty, !text.isEmpty else { return (s, nil) }
    return (text, due)
}

/// Whether a row matches what is typed in the input (every word, ignoring case). The "@…" part is ignored.
func matchesQuery(_ text: String, _ query: String) -> Bool {
    let words = splitDue(query).text.lowercased().split(separator: " ")
    let t = text.lowercased()
    return words.allSatisfy { t.contains($0) }
}

// MARK: - Opening with ⌘⇧ alone

/// Recognizes a tap of Command+Shift on their own: both pressed, nothing else typed, both let go
/// within `maxSeconds`. Pressing them as part of a shortcut (⌘⇧4, ⌘⇧T …) does not count.
struct ModifierTap {
    static let maxSeconds = 0.8
    private var armedAt: Double?

    /// Feed every change of the modifier keys. Returns true when the tap is complete.
    mutating func flagsChanged(command: Bool, shift: Bool, other: Bool, at time: Double) -> Bool {
        if command && shift && !other {
            if armedAt == nil { armedAt = time }
            return false
        }
        if !command && !shift && !other, let start = armedAt {
            armedAt = nil
            return time - start <= Self.maxSeconds
        }
        // only one of them is still held: keep waiting for the other to be let go
        if (command != shift) && !other { return false }
        armedAt = nil
        return false
    }

    /// Any ordinary key in between means it was a shortcut, not a tap.
    mutating func keyDown() { armedAt = nil }
}

// MARK: - Command palette (⌘K or :)

/// Everything that would otherwise need the mouse.
enum Command: CaseIterable, Equatable {
    case new, refresh, linear, copyInstructions, revealFile, accessibility, toggleMenuBar, toggleLogin, quit

    var title: String {
        switch self {
        case .new: return tr("New to-do", "新しく作る")
        case .refresh: return tr("Refresh", "更新")
        case .linear: return tr("Linear settings (API key, current cycle)", "Linear の設定（API キー・今のサイクル）")
        case .copyInstructions: return tr("Copy instructions for Claude Code", "Claude Code 向けの指示をコピー")
        case .revealFile: return tr("Show the list file in Finder", "一覧のファイルを Finder で見る")
        case .accessibility: return tr("Open with ⌘⇧ alone (allow Accessibility)", "⌘⇧ だけで開く（アクセシビリティを許可）")
        case .toggleMenuBar: return tr("Show in menu bar: on / off", "メニューバーにも出す：オン・オフ")
        case .toggleLogin: return tr("Launch at login: on / off", "ログイン時に起動：オン・オフ")
        case .quit: return tr("Quit TodoBar", "TodoBar を終了")
        }
    }

    var key: String? {
        switch self {
        case .new: return "n"
        case .refresh: return "r"
        default: return nil
        }
    }

    /// Commands whose title matches what is typed in the palette.
    static func filtered(_ query: String) -> [Command] {
        allCases.filter { matchesQuery($0.title, query) }
    }
}
