// Language choice for TodoBar.app. Foundation only, so app/test.sh can test it without AppKit.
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

/// One to-do as the app sees it (from `todobar json`).
struct Todo: Equatable {
    let id: Int
    let text: String
    let done: Bool
    let doneAt: Int?

    init(id: Int, text: String, done: Bool, doneAt: Int?) {
        self.id = id
        self.text = text
        self.done = done
        self.doneAt = doneAt
    }

    init?(_ obj: [String: Any]) {
        guard let id = obj["id"] as? Int, let text = obj["text"] as? String else { return nil }
        self.init(id: id, text: text, done: (obj["done"] as? Bool) ?? false, doneAt: obj["done_at"] as? Int)
    }
}

/// What `todobar json` prints, parsed.
struct Snapshot: Equatable {
    var bar: String
    var todos: [Todo]

    static func parse(_ json: String) -> Snapshot? {
        guard let data = json.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let bar = obj["bar"] as? String
        else { return nil }
        let todos = ((obj["todos"] as? [[String: Any]]) ?? []).compactMap(Todo.init)
        return Snapshot(bar: bar, todos: todos)
    }

    var open: [Todo] { todos.filter { !$0.done } }

    /// The short menu bar text: "☐ 3", or "☑" when nothing is left.
    var compactBar: String {
        let n = open.count
        return n == 0 ? "☑" : "☐ \(n)"
    }

    /// The most recently finished ones first, at most `limit`.
    func recentlyDone(limit: Int) -> [Todo] {
        Array(todos.filter(\.done).sorted { ($0.doneAt ?? 0) > ($1.doneAt ?? 0) }.prefix(limit))
    }
}

/// The text to paste into CLAUDE.md so Claude Code adds to the list.
func claudeInstructions(cliPath: String) -> String {
    tr("""
    ## To-do list (todobar)
    My to-do list is shown in the macOS menu bar. Use this command to keep it current:
    - Add: `\(cliPath) add --from claude "what to do"` (`--top` to make it the next one)
    - See: `\(cliPath) list`
    - Finish: `\(cliPath) done ID`
    When you find something I should do later (a follow-up, a check, something waiting on me), add it.
    Keep each item short, one line, and say what to do.
    """, """
    ## ToDo（todobar）
    私の ToDo は Mac のメニューバーに出ています。次のコマンドで更新してください。
    - 足す: `\(cliPath) add --from claude "やること"`（次にやるものは `--top`）
    - 見る: `\(cliPath) list`
    - 終える: `\(cliPath) done 番号`
    作業の中で、あとで私がやること（続きの作業・確認・私の返事待ちのもの）が出てきたら足してください。
    1 件は短く 1 行で、何をするかが分かるように書いてください。
    """)
}
