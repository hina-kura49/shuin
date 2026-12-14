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
    let doneAt: Int?
    let source: String?
    let dueKey: String?
    let dueState: DueState?

    init(id: Int, text: String, done: Bool = false, doneAt: Int? = nil, source: String? = nil,
         dueKey: String? = nil, dueState: DueState? = nil) {
        self.id = id
        self.text = text
        self.done = done
        self.doneAt = doneAt
        self.source = source
        self.dueKey = dueKey
        self.dueState = dueState
    }

    init?(_ obj: [String: Any]) {
        guard let id = obj["id"] as? Int, let text = obj["text"] as? String else { return nil }
        self.init(id: id, text: text, done: (obj["done"] as? Bool) ?? false, doneAt: obj["done_at"] as? Int,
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

// MARK: - Keyboard

/// One row the keyboard can select in the panel.
enum NavItem: Hashable {
    case todo(Int), done(Int), linear(String)

    var section: Int {
        switch self {
        case .todo: return 0
        case .done: return 1
        case .linear: return 2
        }
    }
}

/// The rows in the order the panel shows them.
func navItems(_ s: Snapshot, showDone: Bool, doneLimit: Int, linear: [String], showLinear: Bool) -> [NavItem] {
    s.open.map { .todo($0.id) }
        + (showDone ? s.recentlyDone(limit: doneLimit).map { .done($0.id) } : [])
        + (showLinear ? linear.map { .linear($0) } : [])
}

/// The row after moving `by` rows (clamped at both ends). With nothing selected, the first row.
func moved(_ sel: NavItem?, in items: [NavItem], by: Int) -> NavItem? {
    guard !items.isEmpty else { return nil }
    guard let sel, let i = items.firstIndex(of: sel) else { return items.first }
    return items[min(max(i + by, 0), items.count - 1)]
}

/// The first row of the next (`dir` 1) or previous (`dir` -1) section that has rows.
func jumpedSection(_ sel: NavItem?, in items: [NavItem], dir: Int) -> NavItem? {
    guard let sel, items.contains(sel) else { return items.first }
    let sections = Array(Set(items.map(\.section))).sorted()
    guard let i = sections.firstIndex(of: sel.section) else { return sel }
    let j = i + dir
    guard sections.indices.contains(j) else { return sel }
    return items.first { $0.section == sections[j] }
}

/// After the selected row went away (finished, deleted), the row now at its old place.
func reselected(_ sel: NavItem?, oldItems: [NavItem], newItems: [NavItem]) -> NavItem? {
    guard let sel else { return nil }
    if newItems.contains(sel) { return sel }
    guard !newItems.isEmpty else { return nil }
    let i = oldItems.firstIndex(of: sel) ?? 0
    // prefer a row of the same section
    let same = newItems.filter { $0.section == sel.section }
    if !same.isEmpty {
        let before = oldItems.prefix(i).filter { $0.section == sel.section }.count
        return same[min(before, same.count - 1)]
    }
    return newItems[min(i, newItems.count - 1)]
}

/// What a key does in the list (when no text field is being typed in).
enum ListKey: Equatable {
    case down, up, prevSection, nextSection, first, last
    case activate, dueDate, edit, top, delete, add, search, palette, refresh, toggleDone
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
    case KeyCode.left: return .prevSection
    case KeyCode.right: return .nextSection
    case KeyCode.enter, KeyCode.space: return .activate
    case KeyCode.delete: return .delete
    default: break
    }
    switch chars {
    case "j": return .down
    case "k": return .up
    case "h": return .prevSection
    case "l": return .nextSection
    case "g": return .first
    case "G": return .last
    case "x": return .activate
    case "d": return .dueDate
    case "e": return .edit
    case "t": return .top
    case "a", "i", "n": return .add
    case "/": return .search
    case ":": return .palette
    case "r": return .refresh
    case "v": return .toggleDone
    default: return nil
    }
}

/// Where the keyboard is: the list (h/j/k/l work), the input at the top, or a row being edited.
/// Tab switches between the input and the list.
enum Focus: Hashable {
    case list, add, editText(Int), editDue(Int)

    func tabbed(back: Bool) -> Focus {
        self == .add ? .list : .add
    }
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

// MARK: - Opening with ⌃⇧ alone

/// Recognizes a tap of Control+Shift on their own: both pressed, nothing else typed, both let go
/// within `maxSeconds`. Pressing them as part of a shortcut (⌃⇧T, ⌃⇧⌘4 …) does not count.
struct ModifierTap {
    static let maxSeconds = 0.8
    private var armedAt: Double?

    /// Feed every change of the modifier keys. Returns true when the tap is complete.
    mutating func flagsChanged(control: Bool, shift: Bool, other: Bool, at time: Double) -> Bool {
        if control && shift && !other {
            if armedAt == nil { armedAt = time }
            return false
        }
        if !control && !shift && !other, let start = armedAt {
            armedAt = nil
            return time - start <= Self.maxSeconds
        }
        // only one of them is still held: keep waiting for the other to be let go
        if (control != shift) && !other { return false }
        armedAt = nil
        return false
    }

    /// Any ordinary key in between means it was a shortcut, not a tap.
    mutating func keyDown() { armedAt = nil }
}

// MARK: - Command palette (⌘K or :)

/// Everything that would otherwise need the mouse.
enum Command: CaseIterable, Equatable {
    case add, toggleDone, refresh, linear, copyInstructions, revealFile, accessibility, toggleMenuBar, toggleLogin, quit

    var title: String {
        switch self {
        case .add: return tr("Add a to-do", "ToDo を足す")
        case .toggleDone: return tr("Show or hide done", "終えたものを出す・しまう")
        case .refresh: return tr("Refresh", "更新")
        case .linear: return tr("Linear settings (API key, current cycle)", "Linear の設定（API キー・今のサイクル）")
        case .copyInstructions: return tr("Copy instructions for Claude Code", "Claude Code 向けの指示をコピー")
        case .revealFile: return tr("Show the list file in Finder", "一覧のファイルを Finder で見る")
        case .accessibility: return tr("Open with ⌃⇧ alone (allow Accessibility)", "⌃⇧ だけで開く（アクセシビリティを許可）")
        case .toggleMenuBar: return tr("Show in menu bar: on / off", "メニューバーにも出す：オン・オフ")
        case .toggleLogin: return tr("Launch at login: on / off", "ログイン時に起動：オン・オフ")
        case .quit: return tr("Quit TodoBar", "TodoBar を終了")
        }
    }

    var key: String? {
        switch self {
        case .add: return "a"
        case .toggleDone: return "v"
        case .refresh: return "r"
        default: return nil
        }
    }

    /// Commands whose title matches what is typed in the palette.
    static func filtered(_ query: String) -> [Command] {
        allCases.filter { matchesQuery($0.title, query) }
    }
}
