// Tests for the Foundation-only parts of Shuin.app. Run with ./app/test.sh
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
check(barTitle(snap, o, linearCount: nil) == "2 !1", "count and overdue by default")
o.showOverdue = false
check(barTitle(snap, o, linearCount: 4) == "2", "Linear hidden unless turned on")
o.showNext = true
o.showLinear = true
check(barTitle(Snapshot(bar: "", todos: [snap.todos[2]]), o, linearCount: 4) == "1 · a long to-do that d… · L 4",
      "next is cut, Linear count")
check(barTitle(Snapshot(bar: "", todos: []), BarOptions(), linearCount: nil) == "", "nothing left: only the logo")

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

check(claudeInstructions(cliPath: "/x/shuin").contains("/x/shuin add --from claude"), "instructions use the path")

// board
let cols: [[NavItem]] = [[.todo(1), .todo(2), .todo(3)], [], [.done(9)], [.linear("A"), .linear("B")]]
check(gridMoved(nil, in: cols, dx: 0, dy: 1) == .todo(1), "nothing selected → first card")
check(gridMoved(.todo(1), in: cols, dx: 0, dy: 1) == .todo(2), "j")
check(gridMoved(.todo(1), in: cols, dx: 0, dy: -1) == .todo(1), "k at the top stays")
check(gridMoved(.todo(3), in: cols, dx: 0, dy: 1) == .todo(3), "j at the bottom stays")
check(gridMoved(.todo(3), in: cols, dx: 1, dy: 0) == .done(9), "l skips the empty column, row clamped")
check(gridMoved(.done(9), in: cols, dx: 1, dy: 0) == .linear("A"), "l → Linear")
check(gridMoved(.linear("B"), in: cols, dx: -1, dy: 0) == .done(9), "h")
check(gridMoved(.todo(2), in: cols, dx: -1, dy: 0) == .todo(2), "h at the left edge stays")
check(gridMoved(.linear("B"), in: cols, dx: 1, dy: 0) == .linear("B"), "l at the right edge stays")
let after: [[NavItem]] = [[.todo(1), .todo(3)], [.todo(2)], [.done(9)], []]
check(gridReselected(.todo(2), old: cols, new: after) == .todo(2), "the card moved column: keep it")
check(gridReselected(.todo(3), old: cols, new: [[.todo(1)], [], [.done(3)], []]) == .todo(1), "gone → same column")
check(gridReselected(.linear("A"), old: cols, new: [[.todo(1)], [], [.done(9)], []]) == .done(9), "column empty → nearest")
let snapB = Snapshot(bar: "", todos: [Todo(id: 1, text: "a"), Todo(id: 2, text: "b", doing: true), Todo(id: 3, text: "c", done: true, doneAt: 5)])
check(boardColumns(snapB, doneLimit: 5, linear: ["L"]) == [[.todo(1)], [.todo(2)], [.done(3)], [.linear("L")]], "columns")
check(boardColumns(snapB, doneLimit: 5, linear: nil).count == 3, "no Linear column")
// custom columns
var snapC = snapB
snapC.statuses = [BoardStatus(id: "todo", name: "To do", kind: .todo), BoardStatus(id: "s1", name: "Review", kind: .started),
                  BoardStatus(id: "doing", name: "In progress", kind: .started), BoardStatus(id: "done", name: "Done", kind: .done)]
snapC.todos.append(Todo(id: 4, text: "d", doing: true, status: "s1"))
check(boardColumns(snapC, doneLimit: 5, linear: nil) == [[.todo(1)], [.todo(2), .todo(4)], [], [.done(3)]], "a card in a custom column; no status → the first of its kind")
check(snapC.status(of: Todo(id: 9, text: "x", status: "gone")).id == "todo", "unknown status → its kind's first")
check(snapC.statuses[0].title == tr("To do", "やること") && snapC.statuses[1].title == "Review", "default names follow the language")
let lanes = boardLanes(snapC, linear: true)
check(lanes.count == 5 && lanes.last == .linear, "lanes")
check(moveTarget(lanes: lanes, from: 0, dir: 1)?.id == "s1" && moveTarget(lanes: lanes, from: 3, dir: 1) == nil, "move to the next column; not into Linear")
check(moveTarget(lanes: lanes, from: 0, dir: -1) == nil && moveTarget(lanes: lanes, from: 4, dir: -1) == nil, "edges")
check(newCardStatus(lanes: lanes, at: 1).id == "s1" && newCardStatus(lanes: lanes, at: 3).id == "todo"
      && newCardStatus(lanes: lanes, at: 4).id == "todo" && newCardStatus(lanes: lanes, at: nil).id == "todo", "where n puts a card")
check(StatusKind.todo.next == .started && StatusKind.done.next == .todo, "kinds cycle")
let parsed = Snapshot.parse(#"{"bar":"","todos":[{"id":1,"text":"a","created":5,"status":"s1","note":"x\ny"}],"statuses":[{"id":"todo","name":"To do","kind":"todo"},{"id":"s1","name":"R","kind":"started"},{"id":"done","name":"Done","kind":"done"}]}"#)
check(parsed?.statuses.count == 3 && parsed?.todos.first?.note == "x\ny" && parsed?.todos.first?.status == "s1" && parsed?.todos.first?.created == 5, "statuses and notes parse")
check(Snapshot.parse(#"{"bar":"","todos":[]}"#)?.statuses == defaultStatuses, "old answers: the default three")
check(listKey(chars: "j", keyCode: 38) == .down && listKey(chars: "l", keyCode: 37) == .right, "j and l")
check(listKey(chars: "L", keyCode: 37) == .moveRight && listKey(chars: "H", keyCode: 4) == .moveLeft, "H and L move cards")
check(listKey(chars: "J", keyCode: 38) == .moveDown && listKey(chars: "K", keyCode: 40) == .moveUp, "J and K reorder")
check(swapNeighbor(.todo(2), in: cols, dir: 1).map { [$0.0, $0.1] } == [2, 3], "J swaps with the card below")
check(swapNeighbor(.todo(1), in: cols, dir: -1) == nil, "K at the top")
check(swapNeighbor(.done(9), in: cols, dir: 1) == nil && swapNeighbor(.linear("A"), in: cols, dir: 1) == nil, "Done and Linear stay")
check(listKey(chars: "f", keyCode: 3) == .find && listKey(chars: "/", keyCode: 44) == .find, "f finds")
check(listKey(chars: " ", keyCode: KeyCode.space) == nil, "Space is for grabbing, not finishing")
var g = Grab()
g.spaceDown(canGrab: true); check(g.active, "Space down grabs")
g.didMove(); g.spaceUp(); check(!g.active, "hold, move, let go → dropped")
g.spaceDown(canGrab: true); g.spaceUp(); check(g.active, "tap → still holding")
g.didMove(); check(g.active, "move after a tap keeps it")
g.spaceDown(canGrab: true); check(!g.active, "tap again → dropped")
g.spaceUp(); check(!g.active, "the key-up of the drop does nothing")
g.spaceDown(canGrab: false); check(!g.active, "nothing to grab (Done, Linear)")
g.spaceDown(canGrab: true); g.drop(); check(!g.active, "Esc drops")
check(listKey(chars: "x", keyCode: 7) == .finish && listKey(chars: "q", keyCode: 12) == nil, "x finishes, unknown")
check(listKey(chars: "\r", keyCode: KeyCode.enter) == .activate && listKey(chars: "i", keyCode: 34) == .new && listKey(chars: "n", keyCode: 45) == nil, "Enter opens, i makes new")
check(duePresetMoved(0, by: 1) == 1 && duePresetMoved(0, by: -1) == 0 && duePresetMoved(4, by: 1) == 4, "h/l through the deadline choices")
let sortSet = [Todo(id: 1, text: "b", dueKey: "2026-12-20", created: 3, priority: 3),
               Todo(id: 2, text: "a", created: 1, priority: 1),
               Todo(id: 3, text: "c", dueKey: "2026-12-18T15:00", created: 2)]
check(SortOrder.manual.sorted(sortSet).map(\.id) == [1, 2, 3], "manual keeps the order")
check(SortOrder.due.sorted(sortSet).map(\.id) == [3, 1, 2], "soonest deadline first, none last")
check(SortOrder.priority.sorted(sortSet).map(\.id) == [2, 1, 3], "urgent first, none last")
check(SortOrder.newest.sorted(sortSet).map(\.id) == [1, 3, 2] && SortOrder.oldest.sorted(sortSet).map(\.id) == [2, 3, 1], "by date")
check(SortOrder.title.sorted(sortSet).map(\.id) == [2, 1, 3], "by title")
check(listKey(chars: "s", keyCode: 1) == .sort, "s sorts")
check(listKey(chars: "w", keyCode: 13) == .spaces, "w: workspaces")
check(listKey(chars: "r", keyCode: 15) == .edit && listKey(chars: "e", keyCode: 14) == .edit, "r / e: rename")
check(listKey(chars: "R", keyCode: 15) == .repeats, "⇧R: repeat")
check(listKey(chars: "?", keyCode: 44) == .help, "?: help")
check(TutorialStep.move.progress == "1 / 6" && TutorialStep.end.progress == "6 / 6", "tutorial progress")
check(spaceTitle(tutorialSpace) == tr("Tutorial", "チュートリアル") && tutorialCards.count == 7 && tutorialCards[0].1 == "todo" && tutorialCards[6].1 == "doing", "tutorial board")
check(Command.help.key == "?" && helpSections.count == 4, "help screen")
check(claudeInstructions(cliPath: "/x/shuin-cli").contains("/x/shuin-cli guide"), "instructions point to the guide")
check(repeatTitle("weekly") == tr("Weekly", "毎週") && repeatTitle("every:3") == tr("Every 3 days", "3 日ごと") && repeatTitle(nil) == nil, "repeat titles")
check(repeatChoiceIndex("monthly") == 4 && repeatChoiceIndex(nil) == 0, "repeat picker start")
check(Snapshot.parse(#"{"bar":"","todos":[{"id":1,"text":"a","repeat":"weekly"}]}"#)?.todos.first?.repeatRule == "weekly", "repeat parses")
check(spaceArgs("main") == [] && spaceArgs("") == [] && spaceArgs("仕事") == ["--space", "仕事"], "workspace args")
check(spaceTitle("main") == tr("Main", "メイン") && spaceTitle("仕事") == "仕事", "workspace titles")
check(listKey(chars: "p", keyCode: 35) == .priority, "p sets the priority")
check(priorityChoiceIndex(0) == 0 && priorityChoiceIndex(3) == 2 && priorityPresets.last?.value == 0, "priority picker")
check(Snapshot.parse(#"{"bar":"","todos":[{"id":1,"text":"a","priority":2}]}"#)?.todos.first?.priority == 2, "priority parses")
check(duePresets.first?.when == "today" && duePresets.last?.when == "none", "deadline choices")
check(addedID("added #12: buy milk (due 2026-12-20)") == 12 && addedID("nope") == nil, "id from add")
check(Focus.newCard(1).tabbed(back: false) == .add, "Tab from a new card")
check(Focus.add.tabbed(back: false) == .list && Focus.list.tabbed(back: false) == .add, "Tab switches")
check(Focus.editDue(3).tabbed(back: false) == .add, "Tab from an edit")
check(splitDue("Buy milk @tomorrow 9:00") == ("Buy milk", "tomorrow 9:00"), "split deadline")
check(splitDue("mail a@b.c") == ("mail a@b.c", nil), "an @ inside a word is not a deadline")
check(splitDue("@明日") == ("@明日", nil), "deadline without text")
check(splitDue("  DEV-1 を見る  @金曜 ") == ("DEV-1 を見る", "金曜"), "trim")
check(matchesQuery("Review the PR", "pr rev") && !matchesQuery("Review", "pr"), "every word, any order")
check(matchesQuery("anything", "") && matchesQuery("Review", "rev @明日"), "empty query, deadline ignored")

// ⌘⇧ tap
var tap = ModifierTap()
check(!tap.flagsChanged(command: true, shift: false, other: false, at: 0), "cmd down")
check(!tap.flagsChanged(command: true, shift: true, other: false, at: 0.1), "both down")
check(!tap.flagsChanged(command: false, shift: true, other: false, at: 0.2), "cmd up first")
check(tap.flagsChanged(command: false, shift: false, other: false, at: 0.3), "both up → open")
_ = tap.flagsChanged(command: true, shift: true, other: false, at: 1)
tap.keyDown()
check(!tap.flagsChanged(command: false, shift: false, other: false, at: 1.2), "⌘⇧4 is a shortcut, not a tap")
_ = tap.flagsChanged(command: true, shift: true, other: false, at: 2)
check(!tap.flagsChanged(command: true, shift: true, other: true, at: 2.1), "⌃ joins")
check(!tap.flagsChanged(command: false, shift: false, other: false, at: 2.2), "with ⌃ it does not count")
_ = tap.flagsChanged(command: true, shift: true, other: false, at: 3)
check(!tap.flagsChanged(command: false, shift: false, other: false, at: 5), "held too long")
check(!tap.flagsChanged(command: false, shift: false, other: false, at: 6), "nothing held")
_ = tap.flagsChanged(command: true, shift: true, other: false, at: 7)
check(!tap.flagsChanged(command: false, shift: false, other: false, at: 7.3, keyDownAgo: 0.1),
      "⌘⇧3 for a screenshot: the system took the 3, but a key went down while held")
_ = tap.flagsChanged(command: true, shift: true, other: false, at: 8)
check(tap.flagsChanged(command: false, shift: false, other: false, at: 8.3, keyDownAgo: 2),
      "the last key was before ⌘⇧ → still a tap")

// palette
check(Command.filtered("").count == Command.allCases.count, "all commands")
check(Command.filtered(lang == .ja ? "linear" : "linear") == [.linear], "filter")

if failures > 0 { print("\(failures) failed"); exit(1) }
print("all app tests passed")
