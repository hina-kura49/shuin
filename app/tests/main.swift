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
{"bar":"☐ 2 · b","open":2,"overdue":1,"today":0,"todos":[
 {"id":2,"text":"b","done":false,"created":1,"due":"2026-12-13T10:00","due_state":"overdue","source":"claude"},
 {"id":1,"text":"a","done":true,"created":1,"done_at":10},
 {"id":3,"text":"a long to-do that does not fit","done":false,"created":1},
 {"id":4,"text":"d","done":true,"created":1,"done_at":20}]}
"""
let snap = Snapshot.parse(json)!
check(snap.open.map(\.id) == [2, 3], "open items keep their order")
check(snap.recentlyDone(limit: 1).map(\.id) == [4], "newest finished first")
check(snap.overdue == 1, "overdue count")
check(snap.todos[0].dueState == .overdue && snap.todos[0].source == "claude", "due state and source")
check(Snapshot.parse("not json") == nil, "bad JSON")
check(Snapshot.parse("{\"todos\":[]}") == nil, "no bar text")

// menu bar text
var o = BarOptions()
check(barTitle(snap, o, linearCount: nil) == "☐ 2 !1", "count and overdue by default")
o.showOverdue = false
check(barTitle(snap, o, linearCount: 4) == "☐ 2", "Linear hidden unless turned on")
o.showNext = true
o.showLinear = true
check(barTitle(Snapshot(bar: "", todos: [snap.todos[2]]), o, linearCount: 4) == "☐ 1 · a long to-do that d… · L 4",
      "next is cut, Linear count")
check(barTitle(Snapshot(bar: "", todos: []), BarOptions(), linearCount: nil) == "☑", "nothing left")

// deadline labels
let today = DateComponents(year: 2026, month: 12, day: 14) // a Monday
var cal = Calendar(identifier: .gregorian)
cal.timeZone = TimeZone(identifier: "Asia/Tokyo")!
func label(_ k: String) -> String { Due(k)!.label(today: today, calendar: cal) }
check(label("2026-12-14T15:00") == tr("Today", "今日") + " 15:00", "today with time")
check(label("2026-12-15") == tr("Tomorrow", "明日"), "tomorrow")
check(label("2026-12-13T09:05") == tr("Yesterday", "昨日") + " 9:05", "yesterday")
check(label("2026-12-18") == tr("Fri", "金曜"), "weekday this week")
check(label("2026-12-24T09:00") == "12/24 9:00", "later this year")
check(label("2027-01-05") == "2027/1/5", "next year")
check(Due("2026-12-xx") == nil && Due("2026-12-14T9") == nil, "bad keys")

// Linear
let linearJSON = """
{"data":{"viewer":{"assignedIssues":{"nodes":[
 {"identifier":"DEV-2","title":"low","url":"https://linear.app/x/DEV-2","priority":4,"dueDate":null,"state":{"name":"Todo","type":"unstarted"}},
 {"identifier":"DEV-3","title":"none","url":"u","priority":0,"state":{"name":"Todo","type":"unstarted"}},
 {"identifier":"DEV-1","title":"doing","url":"u","priority":3,"dueDate":"2026-12-20","state":{"name":"In Progress","type":"started"}},
 {"identifier":"DEV-4","title":"urgent","url":"u","priority":1,"state":{"name":"Todo","type":"unstarted"}}]}}}}
"""
if case .success(let issues) = Linear.parse(Data(linearJSON.utf8)) {
    check(issues.map(\.identifier) == ["DEV-1", "DEV-4", "DEV-2", "DEV-3"], "started first, then priority, none last")
    check(issues[0].dueDate == "2026-12-20", "due date")
} else {
    check(false, "Linear answer parses")
}
let authErr = #"{"errors":[{"message":"Authentication required","extensions":{"code":"AUTHENTICATION_ERROR"}}]}"#
check(Linear.parse(Data(authErr.utf8)) == .failure(.badKey), "bad key")
check(Linear.query(activeCycleOnly: true).contains("isActive"), "cycle filter")
check(!Linear.query(activeCycleOnly: false).contains("cycle"), "no cycle filter")

check(claudeInstructions(cliPath: "/x/todobar").contains("/x/todobar add --from claude"), "instructions use the path")

// keyboard
let items: [NavItem] = [.todo(1), .todo(2), .done(9), .linear("DEV-1"), .linear("DEV-2")]
check(moved(nil, in: items, by: 1) == .todo(1), "nothing selected → first")
check(moved(.todo(1), in: items, by: 1) == .todo(2), "j")
check(moved(.todo(1), in: items, by: -1) == .todo(1), "k at the top stays")
check(moved(.linear("DEV-2"), in: items, by: 1) == .linear("DEV-2"), "j at the bottom stays")
check(jumpedSection(.todo(2), in: items, dir: 1) == .done(9), "l → next section")
check(jumpedSection(.done(9), in: items, dir: 1) == .linear("DEV-1"), "l → Linear")
check(jumpedSection(.linear("DEV-2"), in: items, dir: -1) == .done(9), "h → previous section")
check(jumpedSection(.todo(1), in: items, dir: -1) == .todo(1), "h at the first section stays")
check(reselected(.todo(2), oldItems: items, newItems: [.todo(1), .done(2), .done(9)]) == .todo(1),
      "finished last to-do → the one above")
check(reselected(.todo(1), oldItems: items, newItems: [.todo(2), .done(1)]) == .todo(2), "finished first → next")
check(reselected(.todo(1), oldItems: [.todo(1)], newItems: [.done(1)]) == .done(1), "no to-dos left → other section")
check(navItems(snap, showDone: false, doneLimit: 5, linear: ["A"], showLinear: true) == [.todo(2), .todo(3), .linear("A")],
      "rows in order, done hidden")
check(listKey(chars: "j", keyCode: 38) == .down && listKey(chars: "", keyCode: KeyCode.up) == .up, "j and ↑")
check(listKey(chars: "x", keyCode: 7) == .activate && listKey(chars: "\r", keyCode: KeyCode.enter) == .activate, "x and Enter")
check(listKey(chars: "q", keyCode: 12) == nil, "unknown key")
check(Focus.add.tabbed(back: false) == .list && Focus.list.tabbed(back: false) == .add, "Tab switches")
check(Focus.editDue(3).tabbed(back: false) == .add, "Tab from an edit")
check(splitDue("Buy milk @tomorrow 9:00") == ("Buy milk", "tomorrow 9:00"), "split deadline")
check(splitDue("mail a@b.c") == ("mail a@b.c", nil), "an @ inside a word is not a deadline")
check(splitDue("@明日") == ("@明日", nil), "deadline without text")
check(splitDue("  DEV-1 を見る  @金曜 ") == ("DEV-1 を見る", "金曜"), "trim")
check(matchesQuery("Review the PR", "pr rev") && !matchesQuery("Review", "pr"), "every word, any order")
check(matchesQuery("anything", "") && matchesQuery("Review", "rev @明日"), "empty query, deadline ignored")

// ⌃⇧ tap
var tap = ModifierTap()
check(!tap.flagsChanged(control: true, shift: false, other: false, at: 0), "ctrl down")
check(!tap.flagsChanged(control: true, shift: true, other: false, at: 0.1), "both down")
check(!tap.flagsChanged(control: false, shift: true, other: false, at: 0.2), "ctrl up first")
check(tap.flagsChanged(control: false, shift: false, other: false, at: 0.3), "both up → open")
_ = tap.flagsChanged(control: true, shift: true, other: false, at: 1)
tap.keyDown()
check(!tap.flagsChanged(control: false, shift: false, other: false, at: 1.2), "⌃⇧T is a shortcut, not a tap")
_ = tap.flagsChanged(control: true, shift: true, other: false, at: 2)
check(!tap.flagsChanged(control: true, shift: true, other: true, at: 2.1), "⌘ joins")
check(!tap.flagsChanged(control: false, shift: false, other: false, at: 2.2), "with ⌘ it does not count")
_ = tap.flagsChanged(control: true, shift: true, other: false, at: 3)
check(!tap.flagsChanged(control: false, shift: false, other: false, at: 5), "held too long")
check(!tap.flagsChanged(control: false, shift: false, other: false, at: 6), "nothing held")

// palette
check(Command.filtered("").count == Command.allCases.count, "all commands")
check(Command.filtered(lang == .ja ? "linear" : "linear") == [.linear], "filter")

if failures > 0 { print("\(failures) failed"); exit(1) }
print("all app tests passed")
