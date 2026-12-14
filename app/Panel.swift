// The panel that opens from the menu bar (or with ⌃⇧T). Everything works from the keyboard:
// j/k move, h/l jump between sections, x or Enter finishes, d sets the deadline, e edits, t moves
// to the top, ⌫ twice deletes, a adds, Tab goes add → deadline → list, Esc closes.
import AppKit
import SwiftUI

let doneShownLimit = 20

/// The state the panel shows. All changes to the list go through the CLI.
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
    @Published var showDone = false
    @Published var showLinear = true
    @Published var draft = ""          // the text of the row being edited (text or deadline)
    @Published var newText = ""
    @Published var newDue = ""
    @Published var pendingDelete: Int?  // ⌫ once marks, ⌫ again deletes

    var linearFetchedAt: Date?
    let cliPath: String
    var onChange: () -> Void = {}
    var close: () -> Void = {}

    init(cliPath: String) { self.cliPath = cliPath }

    var items: [NavItem] {
        navItems(snapshot, showDone: showDone, doneLimit: doneShownLimit, linear: linear.map(\.identifier),
                 showLinear: hasLinearKey && showLinear)
    }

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
        let old = items
        snapshot = snap
        selection = reselected(selection, oldItems: old, newItems: items)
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
                let old = self.items
                switch result {
                case .success(let issues): self.linear = issues; self.linearError = nil
                case .failure(let e): self.linearError = e
                }
                self.selection = reselected(self.selection, oldItems: old, newItems: self.items)
                self.onChange()
            }
        }
    }

    // MARK: actions shared by keys and clicks

    /// Called each time the panel opens: start in the list, on the first row.
    func opened() {
        focus = .list
        pendingDelete = nil
        lastError = nil
        if selection == nil || !items.contains(selection!) { selection = items.first }
    }

    func finish(_ id: Int) { change(["done", String(id)]) }
    func reopen(_ id: Int) { change(["undo", String(id)]) }
    func top(_ id: Int) { change(["top", String(id)]) }

    func startDue(_ id: Int) {
        selection = .todo(id)
        draft = snapshot.todos.first { $0.id == id }?.dueKey?.replacingOccurrences(of: "T", with: " ") ?? ""
        focus = .editDue(id)
    }

    func startEdit(_ id: Int) {
        selection = .todo(id)
        draft = snapshot.todos.first { $0.id == id }?.text ?? ""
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

    func add() {
        let text = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        var args = ["add"]
        let due = newDue.trimmingCharacters(in: .whitespaces)
        if !due.isEmpty { args += ["--due", due] }
        change(args + ["--", text]) { ok in
            if ok { self.newText = ""; self.newDue = ""; self.focus = .add }
        }
    }

    func open(_ identifier: String) {
        guard let s = linear.first(where: { $0.identifier == identifier })?.url, let u = URL(string: s) else { return }
        NSWorkspace.shared.open(u)
    }

    // MARK: keys

    /// Handle a key typed while the panel is open. Returns false to let a text field have it.
    func handleKey(_ e: NSEvent, typing: Bool) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .control, .option])
        if e.keyCode == KeyCode.escape {
            if focus != .list || typing {
                focus = .list
                NSApp.keyWindow?.makeFirstResponder(nil)
                focus = .list
            } else if pendingDelete != nil {
                pendingDelete = nil
            } else {
                close()
            }
            return true
        }
        if e.keyCode == KeyCode.tab && mods.isEmpty {
            focus = focus.tabbed(back: e.modifierFlags.contains(.shift))
            return true
        }
        // Enter, typing and ⌘-shortcuts belong to the text field (Enter submits there)
        guard focus == .list, !typing, mods.isEmpty else { return false }
        guard let key = listKey(chars: e.characters ?? "", keyCode: e.keyCode) else { return true }
        if key != .delete { pendingDelete = nil }
        let items = self.items
        switch key {
        case .down: selection = moved(selection, in: items, by: 1)
        case .up: selection = moved(selection, in: items, by: -1)
        case .nextSection: selection = jumpedSection(selection, in: items, dir: 1)
        case .prevSection: selection = jumpedSection(selection, in: items, dir: -1)
        case .first: selection = items.first
        case .last: selection = items.last
        case .add: focus = .add
        case .refresh: refresh(); refreshLinear(force: true)
        case .toggleDone:
            showDone.toggle()
            if showDone, let first = items.first(where: { $0.section == 1 }) ?? self.items.first(where: { $0.section == 1 }) {
                selection = first
            } else if case .done = selection {
                selection = self.items.first
            }
        case .activate:
            switch selection {
            case .todo(let id): finish(id)
            case .done(let id): reopen(id)
            case .linear(let ident): open(ident)
            case nil: selection = items.first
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

struct PanelView: View {
    @ObservedObject var model: AppModel
    var actions: PanelActions
    @FocusState private var field: Focus?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            addRow.padding(.horizontal, 12).padding(.bottom, 8)
            if let e = model.lastError {
                Text(e).font(.caption).foregroundColor(.red).padding(.horizontal, 12).padding(.bottom, 6)
            }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if model.failed {
                            note(tr("Could not read the list: ", "一覧を読めませんでした: ") + model.cliPath)
                        }
                        if model.snapshot.open.isEmpty {
                            note(tr("Nothing to do 🎉", "やることはありません 🎉"))
                        }
                        ForEach(model.snapshot.open) { t in
                            TodoRow(todo: t, model: model, field: $field).id(NavItem.todo(t.id))
                        }
                        doneSection
                        linearSection
                    }
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: 440)
                .onChange(of: model.selection) { sel in
                    if let sel { proxy.scrollTo(sel) }
                }
            }
            Divider()
            footer
        }
        .frame(width: 400)
        // keep the model's focus and SwiftUI's in step
        .onChange(of: model.focus) { f in
            let want: Focus? = f == .list ? nil : f
            if field != want { field = want }
            if f == .list { DispatchQueue.main.async { NSApp.keyWindow?.makeFirstResponder(nil) } }
        }
        .onChange(of: field) { f in
            if let f, model.focus != f { model.focus = f }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("ToDo").font(.headline)
            let s = model.snapshot
            Text(tr("\(s.open.count) left", "残り \(s.open.count)")).foregroundColor(.secondary)
            if s.overdue > 0 { Text(tr("\(s.overdue) overdue", "期限切れ \(s.overdue)")).foregroundColor(.red) }
            if s.dueToday > 0 { Text(tr("\(s.dueToday) today", "今日 \(s.dueToday)")).foregroundColor(.orange) }
            Spacer()
            Text("⌃⇧T").font(.caption).foregroundColor(.secondary)
        }
        .font(.callout)
        .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 8)
    }

    private var addRow: some View {
        HStack(spacing: 6) {
            TextField(tr("Add a to-do… (a)", "ToDo を足す…（a）"), text: $model.newText)
                .textFieldStyle(.roundedBorder)
                .focused($field, equals: .add)
                .onSubmit(model.add)
            TextField(tr("Due", "期限"), text: $model.newDue)
                .textFieldStyle(.roundedBorder)
                .frame(width: 96)
                .focused($field, equals: .addDue)
                .help(tr("12/20 15:00, tomorrow, fri, +3d", "12/20 15:00、明日 9時、金曜、+3d など"))
                .onSubmit(model.add)
            Button(action: model.add) { Image(systemName: "plus") }
                .disabled(model.newText.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    @ViewBuilder private var doneSection: some View {
        let done = model.snapshot.recentlyDone(limit: doneShownLimit)
        if !done.isEmpty {
            sectionHeader(tr("Done (\(done.count)) — v", "終えたもの（\(done.count)）— v"), open: $model.showDone) {
                Button(tr("Clear", "片付ける")) { model.change(["clear"]) }
                    .buttonStyle(.borderless).font(.caption)
            }
            if model.showDone {
                ForEach(done) { t in
                    HStack(spacing: 8) {
                        Button { model.reopen(t.id) } label: {
                            Image(systemName: "checkmark.circle.fill").foregroundColor(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help(tr("Bring back", "戻す"))
                        Text(t.text).strikethrough().foregroundColor(.secondary).lineLimit(1)
                        Spacer()
                        if model.pendingDelete == t.id { deleteHint }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 3)
                    .background(selectedBackground(.done(t.id)))
                    .id(NavItem.done(t.id))
                }
            }
        }
    }

    @ViewBuilder private var linearSection: some View {
        if model.hasLinearKey {
            sectionHeader("Linear" + (model.linear.isEmpty ? "" : "（\(model.linear.count)）"), open: $model.showLinear) {
                if model.linearLoading { ProgressView().controlSize(.small) }
                Button { model.refreshLinear(force: true) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help(tr("Refresh (r)", "更新（r）"))
            }
            if model.showLinear {
                if let e = model.linearError { note(e.message) }
                ForEach(model.linear) { issue in
                    LinearRow(issue: issue, selected: model.selection == .linear(issue.identifier)) {
                        model.selection = .linear(issue.identifier)
                        model.open(issue.identifier)
                    }
                    .id(NavItem.linear(issue.identifier))
                }
                if model.linear.isEmpty && model.linearError == nil && !model.linearLoading {
                    note(tr("No open issues assigned to you.", "あなたの担当の開いた課題はありません。"))
                }
            }
        }
    }

    private var deleteHint: some View {
        Text(tr("⌫ again to delete", "もう一度 ⌫ で消す")).font(.caption).foregroundColor(.red)
    }

    private func selectedBackground(_ item: NavItem) -> Color {
        model.selection == item && model.focus == .list ? Color.accentColor.opacity(0.25) : Color.clear
    }

    private func sectionHeader<T: View>(_ title: String, open: Binding<Bool>, @ViewBuilder trailing: () -> T) -> some View {
        HStack {
            Button { open.wrappedValue.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: open.wrappedValue ? "chevron.down" : "chevron.right").font(.caption2)
                    Text(title).font(.caption).bold()
                }
                .foregroundColor(.secondary)
            }
            .buttonStyle(.borderless)
            Spacer()
            trailing()
        }
        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 4)
    }

    private func note(_ s: String) -> some View {
        Text(s).font(.callout).foregroundColor(.secondary).padding(.horizontal, 12).padding(.vertical, 6)
    }

    private var footer: some View {
        HStack {
            Menu {
                Section(tr("Menu bar shows", "メニューバーに出すもの")) {
                    optionToggle(tr("Overdue count (!)", "期限切れの数（!）"), \.showOverdue)
                    optionToggle(tr("Due today count (⏰)", "今日が期限の数（⏰）"), \.showToday)
                    optionToggle(tr("Next to-do", "次の 1 件"), \.showNext)
                    optionToggle(tr("Linear issue count (L)", "Linear の課題の数（L）"), \.showLinear)
                }
                Divider()
                Button(model.hasLinearKey ? tr("Linear Settings…", "Linear の設定…") : tr("Connect Linear…", "Linear をつなぐ…"),
                       action: actions.linearSettings)
                Button(tr("Copy Instructions for Claude Code", "Claude Code 向けの指示をコピー"), action: actions.copyInstructions)
                Button(tr("Show List File in Finder", "一覧のファイルを Finder で見る"), action: actions.revealFile)
                Toggle(tr("Launch at Login", "ログイン時に起動"), isOn: Binding(get: actions.loginEnabled, set: { _ in actions.toggleLogin() }))
                Divider()
                Button(tr("Quit TodoBar", "TodoBar を終了"), action: { NSApp.terminate(nil) })
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            Spacer()
            Text(tr("j/k move · h/l section · x done · d due · e edit · t top · ⌫⌫ delete · Esc close",
                    "j/k 移動・h/l 区切り・x 完了・d 期限・e 書き直す・t 一番上・⌫⌫ 消す・Esc 閉じる"))
                .font(.caption2).foregroundColor(.secondary).lineLimit(2).multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func optionToggle(_ title: String, _ path: WritableKeyPath<BarOptions, Bool>) -> some View {
        Toggle(title, isOn: Binding(get: { model.options[keyPath: path] }, set: {
            var o = model.options
            o[keyPath: path] = $0
            model.setOptions(o)
        }))
    }
}

/// What the panel asks the app to do (things that need AppKit windows or the login item).
struct PanelActions {
    var linearSettings: () -> Void
    var copyInstructions: () -> Void
    var revealFile: () -> Void
    var loginEnabled: () -> Bool
    var toggleLogin: () -> Void
}

struct TodoRow: View {
    let todo: Todo
    @ObservedObject var model: AppModel
    var field: FocusState<Focus?>.Binding
    @State private var hover = false

    private var selected: Bool { model.selection == .todo(todo.id) && model.focus == .list }
    private var editingDue: Bool { model.focus == .editDue(todo.id) }
    private var editingText: Bool { model.focus == .editText(todo.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Button { model.finish(todo.id) } label: {
                    Image(systemName: "circle").foregroundColor(dueColor ?? .secondary)
                }
                .buttonStyle(.borderless)
                .help(tr("Finish (x)", "完了にする（x）"))
                VStack(alignment: .leading, spacing: 2) {
                    if editingText {
                        TextField("", text: $model.draft)
                            .textFieldStyle(.roundedBorder)
                            .focused(field, equals: .editText(todo.id))
                            .onSubmit { model.submitEdit(todo.id) }
                    } else {
                        Text(todo.text).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                            .onTapGesture(count: 2) { model.startEdit(todo.id) }
                    }
                    HStack(spacing: 6) {
                        if let due = todo.due {
                            Label(due.label(today: Calendar.current.dateComponents([.year, .month, .day], from: Date())),
                                  systemImage: "clock")
                                .foregroundColor(dueColor ?? .secondary)
                        }
                        if let src = todo.source { Text(src).foregroundColor(.secondary) }
                        if model.pendingDelete == todo.id {
                            Text(tr("⌫ again to delete", "もう一度 ⌫ で消す")).foregroundColor(.red)
                        }
                    }
                    .font(.caption)
                }
                Spacer(minLength: 4)
                // the buttons stay while the row is selected or being edited, not only on hover
                if hover || selected || editingDue {
                    HStack(spacing: 6) {
                        Button { model.top(todo.id) } label: { Image(systemName: "arrow.up.to.line") }
                            .help(tr("Make it the next one (t)", "一番上へ（t）"))
                        Button { model.startDue(todo.id) } label: { Image(systemName: "calendar") }
                            .help(tr("Set deadline (d)", "期限を決める（d）"))
                        Button { model.change(["rm", String(todo.id)]) } label: { Image(systemName: "trash") }
                            .help(tr("Delete (⌫⌫)", "消す（⌫⌫）"))
                    }
                    .buttonStyle(.borderless)
                    .foregroundColor(.secondary)
                }
            }
            if editingDue { dueEditor.padding(.leading, 24) }
        }
        .padding(.horizontal, 12).padding(.vertical, 5)
        .background(selected ? Color.accentColor.opacity(0.25) : hover ? Color.primary.opacity(0.06) : Color.clear)
        .onHover { hover = $0 }
    }

    private var dueColor: Color? {
        switch todo.dueState {
        case .overdue: return .red
        case .today: return .orange
        default: return nil
        }
    }

    /// Stays open until Enter, Esc or a button: it lives in the row, so moving the mouse away keeps it.
    private var dueEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(tr("12/20 15:00, tomorrow 9:00, fri — Enter", "12/20 15:00、明日 9時、金曜 — Enter"), text: $model.draft)
                .textFieldStyle(.roundedBorder)
                .focused(field, equals: .editDue(todo.id))
                .onSubmit { model.submitDue(todo.id, model.draft) }
            HStack {
                ForEach([(tr("Today", "今日"), "today"), (tr("Tomorrow", "明日"), "tomorrow"), ("+3d", "+3d"), ("+1w", "+1w")], id: \.1) { item in
                    Button(item.0) { model.submitDue(todo.id, item.1) }
                }
                Button(tr("None", "なし")) { model.submitDue(todo.id, "none") }
                Spacer()
                Button(tr("Cancel (Esc)", "やめる（Esc）")) { model.focus = .list }
            }
            .controlSize(.small)
        }
    }
}

struct LinearRow: View {
    let issue: LinearIssue
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: issue.stateType == "started" ? "circle.lefthalf.filled" : "circle.dashed")
                    .foregroundColor(issue.stateType == "started" ? .yellow : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(issue.title).lineLimit(2).foregroundColor(.primary)
                    HStack(spacing: 6) {
                        Text(issue.identifier)
                        Text(issue.stateName)
                        if let d = issue.dueDate, let due = Due(d) {
                            Label(due.label(today: Calendar.current.dateComponents([.year, .month, .day], from: Date())),
                                  systemImage: "clock")
                        }
                    }
                    .font(.caption).foregroundColor(.secondary)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12).padding(.vertical, 5)
        .background(selected ? Color.accentColor.opacity(0.25) : hover ? Color.primary.opacity(0.06) : Color.clear)
        .onHover { hover = $0 }
        .help(tr("Open in Linear (Enter)", "Linear で開く（Enter）"))
    }
}
