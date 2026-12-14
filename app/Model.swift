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
