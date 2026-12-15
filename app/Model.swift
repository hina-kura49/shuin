// The parts of Shuin.app that need only Foundation, so app/test.sh can test them without AppKit:
// language, the to-dos as read from `shuin json`, the menu bar text and how deadlines are shown.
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

/// One to-do as the app sees it (from `shuin json`).
struct Todo: Equatable, Identifiable {
    let id: Int
    let text: String
    let done: Bool
    let doing: Bool
    let doneAt: Int?
    let source: String?
    let dueKey: String?
    let dueState: DueState?
    /// The column (status id) it is in, as the CLI worked it out.
    let status: String?
    /// The details (several lines).
    let note: String?
    /// Unix seconds.
    let created: Int?
    /// 1 urgent, 2 high, 3 medium, 4 low, 0 none (as in Linear).
    let priority: Int
    /// daily, weekdays, weekly, monthly, every:N — finishing it makes the next one.
    let repeatRule: String?

    init(id: Int, text: String, done: Bool = false, doing: Bool = false, doneAt: Int? = nil, source: String? = nil,
         dueKey: String? = nil, dueState: DueState? = nil, status: String? = nil, note: String? = nil,
         created: Int? = nil, priority: Int = 0, repeatRule: String? = nil) {
        self.priority = priority
        self.repeatRule = repeatRule
        self.id = id
        self.text = text
        self.done = done
        self.doing = doing
        self.doneAt = doneAt
        self.source = source
        self.dueKey = dueKey
        self.dueState = dueState
        self.status = status
        self.note = note
        self.created = created
    }

    init?(_ obj: [String: Any]) {
        guard let id = obj["id"] as? Int, let text = obj["text"] as? String else { return nil }
        self.init(id: id, text: text, done: (obj["done"] as? Bool) ?? false, doing: (obj["doing"] as? Bool) ?? false,
                  doneAt: obj["done_at"] as? Int,
                  source: obj["source"] as? String, dueKey: obj["due"] as? String,
                  dueState: (obj["due_state"] as? String).flatMap(DueState.init(rawValue:)),
                  status: obj["status"] as? String, note: obj["note"] as? String, created: obj["created"] as? Int,
                  priority: (obj["priority"] as? Int) ?? 0, repeatRule: obj["repeat"] as? String)
    }

    /// The kind of column it belongs in when it has no (known) status.
    var kind: StatusKind { done ? .done : doing ? .started : .todo }

    var due: Due? { dueKey.flatMap(Due.init) }
}

/// What a column means: not started, started, or finished.
enum StatusKind: String, CaseIterable {
    case todo, started, done

    var title: String {
        switch self {
        case .todo: return tr("Not started", "未着手")
        case .started: return tr("Started", "進行中")
        case .done: return tr("Done", "完了")
        }
    }

    /// todo → started → done → todo (t in the column settings).
    var next: StatusKind {
        switch self {
        case .todo: return .started
        case .started: return .done
        case .done: return .todo
        }
    }
}

/// A column on the board (`shuin status`).
struct BoardStatus: Hashable {
    let id: String
    let name: String
    let kind: StatusKind

    /// The default three show in the app's language until renamed.
    var title: String {
        switch (id, name) {
        case ("todo", "To do"): return tr("To do", "やること")
        case ("doing", "In progress"): return tr("In progress", "進行中")
        case ("done", "Done"): return tr("Done", "終えたもの")
        default: return name
        }
    }

    init(id: String, name: String, kind: StatusKind) {
        self.id = id
        self.name = name
        self.kind = kind
    }

    init?(_ obj: [String: Any]) {
        guard let id = obj["id"] as? String, let name = obj["name"] as? String,
              let kind = (obj["kind"] as? String).flatMap(StatusKind.init(rawValue:))
        else { return nil }
        self.init(id: id, name: name, kind: kind)
    }
}

let defaultStatuses = [
    BoardStatus(id: "todo", name: "To do", kind: .todo),
    BoardStatus(id: "doing", name: "In progress", kind: .started),
    BoardStatus(id: "done", name: "Done", kind: .done),
]

/// What `shuin json` prints, parsed.
struct Snapshot: Equatable {
    var bar: String
    var todos: [Todo]
    var overdue = 0
    var dueToday = 0
    var statuses = defaultStatuses

    static func parse(_ json: String) -> Snapshot? {
        guard let data = json.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let bar = obj["bar"] as? String
        else { return nil }
        let todos = ((obj["todos"] as? [[String: Any]]) ?? []).compactMap(Todo.init)
        let statuses = ((obj["statuses"] as? [[String: Any]]) ?? []).compactMap(BoardStatus.init)
        return Snapshot(bar: bar, todos: todos, overdue: (obj["overdue"] as? Int) ?? 0,
                        dueToday: (obj["today"] as? Int) ?? 0,
                        statuses: statuses.isEmpty ? defaultStatuses : statuses)
    }

    /// The column a to-do is in: its status if known, else the first of its kind.
    func status(of t: Todo) -> BoardStatus {
        if let id = t.status, let s = statuses.first(where: { $0.id == id }) { return s }
        return statuses.first { $0.kind == t.kind } ?? statuses.first { $0.kind == .todo } ?? defaultStatuses[0]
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
    // the logo is the image beside it; the text is only the numbers
    var parts = [open.isEmpty ? "" : "\(open.count)"]
    if o.showOverdue && s.overdue > 0 { parts[0] += " !\(s.overdue)" }
    if o.showToday && s.dueToday > 0 { parts[0] += " ⏰\(s.dueToday)" }
    if o.showNext, let next = open.first {
        let t = next.text.count > barNextMax ? String(next.text.prefix(barNextMax - 1)) + "…" : next.text
        parts.append(t)
    }
    if o.showLinear, let n = linearCount { parts.append("L \(n)") }
    return parts.filter { !$0.isEmpty }.joined(separator: " · ")
}

/// The text to paste into CLAUDE.md so Claude Code adds to the list.
func claudeInstructions(cliPath: String) -> String {
    tr("""
    ## To-do board (Shuin)
    My to-dos are on a board in the Shuin app. Keep it current with this command:
    - Add: `\(cliPath) add --from claude "what to do"` (`--top` to make it the next one, `--due "12/20 15:00"` for a real deadline)
    - See: `\(cliPath) list`
    - Finish: `\(cliPath) done ID` (only what you added and finished)
    - Details, priority, repeat, columns and workspaces: run `\(cliPath) guide` once.
    When you find something I should do later (a follow-up, a check, something waiting on me), add it.
    Keep each one short, on one line, and say what to do. Check `list` first so it is not added twice.
    """, """
    ## ToDo のボード（Shuin）
    私の ToDo は Shuin というアプリのボードに出ています。次のコマンドで更新してください。
    - 足す: `\(cliPath) add --from claude "やること"`（次にやるものは `--top`、本当の期限があるときだけ `--due "12/20 15:00"`）
    - 見る: `\(cliPath) list`
    - 終える: `\(cliPath) done 番号`（自分で足して、自分で終えたものだけ）
    - 説明・緊急度・繰り返し・列・ワークスペースの使い方は、最初に一度 `\(cliPath) guide` を読んでください。
    作業の中で、あとで私がやること（続きの作業・確認・私の返事待ちのもの）が出てきたら足してください。
    1 件は短く 1 行で、何をするかが分かるように。同じものを二度足さないよう、先に `list` を見てください。
    """)
}

/// The keys, in groups, for the help screen (?).
let helpSections: [(title: String, keys: [(String, String)])] = [
    (tr("Move", "移動"), [
        ("h j k l", tr("Move between cards", "カードを移る")), ("g  G", tr("First / last", "列の最初・最後")),
        ("↵", tr("Open the card", "カードを開く")), ("f", tr("Find", "探す")), ("esc", tr("Back / put away", "戻る・しまう")),
    ]),
    (tr("Cards", "カード"), [
        ("i", tr("New card under this one", "この下に新しく")), ("x", tr("Finish", "完了")), ("r  e", tr("Rename", "名前を変える")),
        ("d", tr("Deadline", "期限")), ("p", tr("Priority", "緊急度")), ("⇧ R", tr("Repeat", "繰り返し")),
        ("t", tr("To the top", "一番上へ")), ("⌘⌫", tr("Delete (twice)", "消す（2 回）")),
    ]),
    (tr("Carry", "運ぶ"), [
        ("space", tr("Grab the card", "カードをつかむ")), ("h j k l", tr("Carry it", "運ぶ")),
        ("space", tr("Put it down", "離す")), ("H L", tr("To the next column", "となりの列へ")),
    ]),
    (tr("Board", "ボード"), [
        ("s", tr("Sort", "並び替え")), ("⇧ space", tr("Workspaces", "ワークスペース")), ("w", tr("Workspaces (same)", "ワークスペース（同じ）")),
        ("⌘ ,", tr("Statuses (columns)", "ステータス（列）")), ("⌘ K", tr("Commands", "コマンド")), ("?", tr("This list", "この一覧")),
    ]),
]

// MARK: - Board and keyboard

/// One card the keyboard can select. Cards in a Done column are `.done`, the others `.todo`.
enum NavItem: Hashable {
    case todo(Int), done(Int), linear(String)
}

/// A column on the board: one of the statuses, or Linear (last, when connected).
enum Lane: Hashable {
    case status(BoardStatus), linear

    var status: BoardStatus? {
        if case .status(let s) = self { return s }
        return nil
    }
}

func boardLanes(_ s: Snapshot, linear: Bool) -> [Lane] {
    s.statuses.map(Lane.status) + (linear ? [.linear] : [])
}

/// How the cards of a (not done) column are ordered. Chosen with s; kept in UserDefaults.
enum SortOrder: String, CaseIterable {
    case manual, due, priority, newest, oldest, title

    static let key = "sortOrder"

    var title: String {
        switch self {
        case .manual: return tr("As you arranged them", "自分で並べた順")
        case .due: return tr("Deadline, soonest first", "期限が近い順")
        case .priority: return tr("Priority, most urgent first", "緊急度が高い順")
        case .newest: return tr("Newest first", "新しい順")
        case .oldest: return tr("Oldest first", "古い順")
        case .title: return tr("By title", "題の順")
        }
    }

    /// Stable: cards that tie keep the order you arranged them in.
    func sorted(_ todos: [Todo]) -> [Todo] {
        let indexed = Array(todos.enumerated())
        func less(_ a: (offset: Int, element: Todo), _ b: (offset: Int, element: Todo)) -> Bool {
            let x = a.element, y = b.element
            switch self {
            case .manual: break
            case .due:
                // no deadline last; "2026-12-20" and "2026-12-20T15:00" compare as text
                if x.dueKey != y.dueKey {
                    guard let dx = x.dueKey else { return false }
                    guard let dy = y.dueKey else { return true }
                    return dx < dy
                }
            case .priority:
                let px = x.priority == 0 ? 9 : x.priority, py = y.priority == 0 ? 9 : y.priority
                if px != py { return px < py }
            case .newest: if x.created != y.created { return (x.created ?? 0) > (y.created ?? 0) }
            case .oldest: if x.created != y.created { return (x.created ?? 0) < (y.created ?? 0) }
            case .title:
                let c = x.text.localizedStandardCompare(y.text)
                if c != .orderedSame { return c == .orderedAscending }
            }
            return a.offset < b.offset
        }
        return indexed.sorted(by: less).map(\.element)
    }
}

/// The cards of each lane, in the same order as `boardLanes`. Done columns show the most recently
/// finished first, at most `doneLimit`; the others follow `sort`.
func boardColumns(_ s: Snapshot, doneLimit: Int, linear: [String]?, sort: SortOrder = .manual) -> [[NavItem]] {
    var cols: [[NavItem]] = s.statuses.map { st in
        let mine = s.todos.filter { s.status(of: $0).id == st.id }
        if st.kind == .done {
            return mine.sorted { ($0.doneAt ?? 0) > ($1.doneAt ?? 0) }.prefix(doneLimit).map { .done($0.id) }
        }
        return sort.sorted(mine).map { .todo($0.id) }
    }
    if let linear { cols.append(linear.map { .linear($0) }) }
    return cols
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

/// The status a card moves to one column left (-1) or right (+1), or nil (an edge, or Linear).
func moveTarget(lanes: [Lane], from c: Int, dir: Int) -> BoardStatus? {
    guard lanes.indices.contains(c), lanes[c].status != nil, lanes.indices.contains(c + dir) else { return nil }
    return lanes[c + dir].status
}

/// The status a new card (i) goes in: the column you are on, unless that is a Done column or Linear;
/// then the first To do column.
func newCardStatus(lanes: [Lane], at c: Int?) -> BoardStatus {
    if let c, lanes.indices.contains(c), let s = lanes[c].status, s.kind != .done { return s }
    return lanes.compactMap(\.status).first { $0.kind == .todo } ?? defaultStatuses[0]
}

/// The card to swap places with when the grabbed card moves up (-1) or down (+1) in its column.
/// Done cards (in the order they were finished) and Linear cards are not reordered.
func swapNeighbor(_ sel: NavItem?, in cols: [[NavItem]], dir: Int) -> (Int, Int)? {
    guard let (c, r) = gridPosition(sel, in: cols),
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
    case help, activate, finish, dueDate, priority, repeats, sort, spaces, edit, top, delete, new, find, palette, refresh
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
    case "p": return .priority
    case "s": return .sort
    case "w": return .spaces
    case "e": return .edit
    case "t": return .top
    case "i", "a": return .new
    case "f", "/": return .find
    case ":": return .palette
    case "?": return .help
    case "r": return .edit
    case "R": return .repeats
    default: return nil
    }
}

/// Where the keyboard is: the list (h/j/k/l work), the input at the top, or a row being edited.
/// Tab switches between the input and the list.
enum Focus: Hashable {
    /// `.add` is the input at the top (find); `.newCard(column)` is a new card being written in a column;
    /// `.editNote(id)` the details of a to-do; `.statusName` a column's name in the column settings.
    case list, add, editText(Int), editDue(Int), newCard(Int), editNote(Int), statusName, editPriority(Int), spaceName
    case editRepeat(Int)

    func tabbed(back: Bool) -> Focus {
        self == .add ? .list : .add
    }
}

/// The choices under the deadline editor, picked with h / l (while nothing is typed) and Enter.
let duePresets: [(label: String, when: String)] = [
    (tr("Today", "今日"), "today"), (tr("Tomorrow", "明日"), "tomorrow"), ("+3d", "+3d"), ("+1w", "+1w"),
    (tr("None", "なし"), "none"),
]

// MARK: - Workspaces (separate boards)

let mainSpace = "main"

/// What to put before a CLI command to use a workspace (nothing for the main one).
func spaceArgs(_ space: String) -> [String] {
    space.isEmpty || space == mainSpace ? [] : ["--space", space]
}

func spaceTitle(_ space: String) -> String {
    if space == tutorialSpace { return tr("Tutorial", "チュートリアル") }
    return space.isEmpty || space == mainSpace ? tr("Main", "メイン") : space
}

// MARK: - Tutorial

/// The workspace the tutorial plays in, so the user's own cards are never touched.
let tutorialSpace = "tutorial"

/// The steps of the tutorial: each is done by actually doing it on a board of sample cards.
enum TutorialStep: Int, CaseIterable {
    case move, column, new, carry, open, finish, end

    var keys: String {
        switch self {
        case .move: return "j k"
        case .column: return "h l"
        case .new: return "i"
        case .carry: return "space"
        case .open: return "↵"
        case .finish: return "x"
        case .end: return "↵"
        }
    }

    var text: String {
        switch self {
        case .move: return tr("Move up and down between cards with j and k.", "j と k で、カードを上下に移ってみましょう。")
        case .column: return tr("Move to the next column with h and l.", "h と l で、となりの列へ移ってみましょう。")
        case .new: return tr("Press i, write a card, and press Enter. It goes right under the selected one.",
                             "i を押して何か書き、Enter で作りましょう。選んでいるカードのすぐ下に入ります。")
        case .carry: return tr("Grab a card with Space, carry it to another column with l (or h), and press Space to put it down.",
                               "Space でカードをつかみ、l（か h）で別の列へ運んで、もう一度 Space で離しましょう。")
        case .open: return tr("Open a card with Enter (details, deadline, priority), then go back with Esc.",
                              "Enter でカードを開き（説明・期限・緊急度）、Esc で戻りましょう。")
        case .finish: return tr("Finish a card with x.", "x でカードを終えましょう。")
        case .end: return tr("That's all. Tap ⌘⇧ anywhere to open Shuin, and press ? for every key. Enter to finish.",
                             "これで終わりです。どこからでも ⌘⇧ で開けます。キーの一覧は ? で。Enter で終えます。")
        }
    }

    /// The card on the tutorial board for this step; it is finished (moves to Done) when the step is done.
    var card: String? {
        switch self {
        case .move: return tr("Try it: move up and down with j and k", "やってみよう：j と k で上下のカードに移る")
        case .column: return tr("Try it: move to the next column with h and l", "やってみよう：h と l でとなりの列へ移る")
        case .new: return tr("Try it: make a card right under this one with i", "やってみよう：i でこのすぐ下に新しいカードを作る")
        case .carry: return tr("Try it: grab a card with Space and carry it to another column", "やってみよう：Space でつかんで別の列へ運ぶ")
        case .open: return tr("Try it: open a card with Enter, back with Esc", "やってみよう：Enter で開いて Esc で戻る")
        case .finish: return tr("Try it: select this card and finish it with x", "やってみよう：このカードを選んで x で終える")
        case .end: return nil
        }
    }

    /// "2 / 6" (the last one is not counted as a task)
    var progress: String { "\(min(rawValue + 1, TutorialStep.allCases.count - 1)) / \(TutorialStep.allCases.count - 1)" }
}

/// The tutorial board: one card per step (in To do, in order), and one in In progress to carry cards next to.
let tutorialCards: [(String, String)] =
    TutorialStep.allCases.compactMap { $0.card.map { ($0, "todo") } }
    + [(tr("In progress: carry a card here with Space and l", "進行中の列。Space と l でカードをここへ運べます"), "doing")]

/// The choices of the repeat picker (r) and the value the CLI takes.
let repeatPresets: [(label: String, value: String)] = [
    (tr("None", "なし"), "none"), (tr("Daily", "毎日"), "daily"), (tr("Weekdays", "平日"), "weekdays"),
    (tr("Weekly", "毎週"), "weekly"), (tr("Monthly", "毎月"), "monthly"),
]

/// "毎週", "3 日ごと"; nil when it does not repeat.
func repeatTitle(_ rule: String?) -> String? {
    guard let rule, rule != "none" else { return nil }
    if let n = rule.split(separator: ":").last.flatMap({ Int($0) }), rule.hasPrefix("every:") {
        return tr("Every \(n) days", "\(n) 日ごと")
    }
    return repeatPresets.first { $0.value == rule }?.label ?? rule
}

/// Where the repeat picker starts.
func repeatChoiceIndex(_ rule: String?) -> Int {
    repeatPresets.firstIndex { $0.value == rule } ?? 0
}

/// The choices of the priority picker (p), in order, and the value the CLI takes.
let priorityPresets: [(label: String, value: Int)] = [
    (tr("Urgent", "緊急"), 1), (tr("High", "高"), 2), (tr("Medium", "中"), 3), (tr("Low", "低"), 4), (tr("None", "なし"), 0),
]

func priorityName(_ p: Int) -> String {
    priorityPresets.first { $0.value == p }?.label ?? tr("None", "なし")
}

/// Where the picker starts: the to-do's priority (none → Urgent, the first).
func priorityChoiceIndex(_ p: Int) -> Int {
    p == 0 ? 0 : priorityPresets.firstIndex { $0.value == p } ?? 0
}

/// h / l in the deadline editor: move between the choices, stopping at the ends.
func duePresetMoved(_ i: Int, by d: Int) -> Int {
    min(max(i + d, 0), duePresets.count - 1)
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
    /// `keyDownAgo` is how long ago the system last saw any key go down. Shortcuts the system takes
    /// for itself (⌘⇧3, ⌘⇧4, ⌘⇧5 for screenshots) never reach us as key events, so this is how
    /// we notice them: a key went down while ⌘⇧ was held, so it was a shortcut, not a tap.
    mutating func flagsChanged(command: Bool, shift: Bool, other: Bool, at time: Double,
                               keyDownAgo: Double = .infinity) -> Bool {
        if command && shift && !other {
            if armedAt == nil { armedAt = time }
            return false
        }
        if !command && !shift && !other, let start = armedAt {
            armedAt = nil
            let held = time - start
            return held <= Self.maxSeconds && keyDownAgo >= held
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
    case help, tutorial, new, spaces, columns, refresh, linear, copyInstructions, revealFile, accessibility, toggleMenuBar, toggleLogin, quit

    var title: String {
        switch self {
        case .help: return tr("Keys and how to use it", "キーと使い方")
        case .tutorial: return tr("Tutorial (learn it by doing)", "チュートリアル（触って覚える）")
        case .new: return tr("New to-do", "新しく作る")
        case .spaces: return tr("Workspaces (switch, new)", "ワークスペース（切り替え・新しく）")
        case .columns: return tr("Statuses (add, rename, reorder, remove)", "ステータスの設定（足す・名前・種類・並び・消す）")
        case .refresh: return tr("Refresh", "更新")
        case .linear: return tr("Linear settings (API key, current cycle)", "Linear の設定（API キー・今のサイクル）")
        case .copyInstructions: return tr("Copy instructions for Claude Code", "Claude Code 向けの指示をコピー")
        case .revealFile: return tr("Show the list file in Finder", "一覧のファイルを Finder で見る")
        case .accessibility: return tr("Open with ⌘⇧ alone (allow Accessibility)", "⌘⇧ だけで開く（アクセシビリティを許可）")
        case .toggleMenuBar: return tr("Show in menu bar: on / off", "メニューバーにも出す：オン・オフ")
        case .toggleLogin: return tr("Launch at login: on / off", "ログイン時に起動：オン・オフ")
        case .quit: return tr("Quit Shuin", "Shuin を終了")
        }
    }

    var key: String? {
        switch self {
        case .help: return "?"
        case .new: return "i"
        case .spaces: return "w"
        case .columns: return "⌘,"
        case .refresh: return "⌘R"
        default: return nil
        }
    }

    /// Commands whose title matches what is typed in the palette.
    static func filtered(_ query: String) -> [Command] {
        allCases.filter { matchesQuery($0.title, query) }
    }
}
