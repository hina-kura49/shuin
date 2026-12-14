// Tests for the Foundation-only parts of TodoBar.app. Run with ./app/test.sh
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FAIL line \(line): \(what)") }
}

check(Lang.from(preferredLanguages: ["ja-JP", "en"]) == .ja, "Japanese first")
check(Lang.from(preferredLanguages: ["en-US", "ja"]) == .en, "English first")
check(Lang.from(preferredLanguages: []) == .en, "no languages")

let json = """
{"bar":"☐ 2 · b","open":2,"todos":[
 {"id":2,"text":"b","done":false,"created":1},
 {"id":1,"text":"a","done":true,"created":1,"done_at":10},
 {"id":3,"text":"c","done":false,"created":1},
 {"id":4,"text":"d","done":true,"created":1,"done_at":20}]}
"""
let snap = Snapshot.parse(json)
check(snap?.bar == "☐ 2 · b", "bar text")
check(snap?.open.map(\.id) == [2, 3], "open items keep their order")
check(snap?.recentlyDone(limit: 1).map(\.id) == [4], "newest finished first")
check(snap?.compactBar == "☐ 2", "short bar text")
check(Snapshot(bar: "☑", todos: []).compactBar == "☑", "short bar text when empty")
check(Snapshot.parse("not json") == nil, "bad JSON")
check(Snapshot.parse("{\"todos\":[]}") == nil, "no bar text")
check(claudeInstructions(cliPath: "/x/todobar").contains("/x/todobar add --from claude"), "instructions use the path")

if failures > 0 { print("\(failures) failed"); exit(1) }
print("all app tests passed")
