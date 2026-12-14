// The window that opens from the menu bar: add a to-do (with a deadline), finish, reorder,
// set deadlines, and see your Linear issues.
import AppKit
import SwiftUI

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
    var linearFetchedAt: Date?
    let cliPath: String
    var onChange: () -> Void = {}

    init(cliPath: String) { self.cliPath = cliPath }

    func refresh() {
        DispatchQueue.global(qos: .utility).async { [cliPath] in
            let r = runCLI(cliPath, ["json"])
            DispatchQueue.main.async {
                if r.ok, let snap = Snapshot.parse(r.out) {
                    self.failed = false
                    if snap != self.snapshot { self.snapshot = snap }
                } else {
                    self.failed = true
                }
                self.onChange()
            }
        }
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
                switch result {
                case .success(let issues): self.linear = issues; self.linearError = nil
                case .failure(let e): self.linearError = e
                }
                self.onChange()
            }
        }
    }
}

struct PanelView: View {
    @ObservedObject var model: AppModel
    var actions: PanelActions
    @State private var newText = ""
    @State private var newDue = ""
    @State private var showDone = false
    @State private var showLinear = true
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            addRow.padding(.horizontal, 12).padding(.bottom, 8)
            if let e = model.lastError {
                Text(e).font(.caption).foregroundColor(.red).padding(.horizontal, 12).padding(.bottom, 6)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if model.failed {
                        note(tr("Could not read the list: ", "一覧を読めませんでした: ") + model.cliPath)
                    }
                    if model.snapshot.open.isEmpty {
                        note(tr("Nothing to do 🎉", "やることはありません 🎉"))
                    }
                    ForEach(model.snapshot.open) { t in
                        TodoRow(todo: t, model: model)
                    }
                    doneSection
                    linearSection
                }
                .padding(.vertical, 4)
            }
            .frame(maxHeight: 440)
            Divider()
            footer
        }
        .frame(width: 380)
        .onAppear { focused = true }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("ToDo").font(.headline)
            let s = model.snapshot
            Text(tr("\(s.open.count) left", "残り \(s.open.count)")).foregroundColor(.secondary)
            if s.overdue > 0 { Text(tr("\(s.overdue) overdue", "期限切れ \(s.overdue)")).foregroundColor(.red) }
            if s.dueToday > 0 { Text(tr("\(s.dueToday) today", "今日 \(s.dueToday)")).foregroundColor(.orange) }
            Spacer()
        }
        .font(.callout)
        .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 8)
    }

    private var addRow: some View {
        HStack(spacing: 6) {
            TextField(tr("Add a to-do…", "ToDo を足す…"), text: $newText)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(add)
            TextField(tr("Due", "期限"), text: $newDue)
                .textFieldStyle(.roundedBorder)
                .frame(width: 96)
                .help(tr("12/20 15:00, tomorrow, fri, +3d", "12/20 15:00、明日 9時、金曜、+3d など"))
                .onSubmit(add)
            Button(action: add) { Image(systemName: "plus") }
                .disabled(newText.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private func add() {
        let text = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        var args = ["add"]
        let due = newDue.trimmingCharacters(in: .whitespaces)
        if !due.isEmpty { args += ["--due", due] }
        model.change(args + ["--", text]) { ok in
            if ok { newText = ""; newDue = "" }
        }
    }

    @ViewBuilder private var doneSection: some View {
        let done = model.snapshot.recentlyDone(limit: 20)
        if !done.isEmpty {
            sectionHeader(tr("Done (\(done.count))", "終えたもの（\(done.count)）"), open: $showDone) {
                Button(tr("Clear", "片付ける")) { model.change(["clear"]) }
                    .buttonStyle(.borderless).font(.caption)
            }
            if showDone {
                ForEach(done) { t in
                    HStack(spacing: 8) {
                        Button { model.change(["undo", String(t.id)]) } label: {
                            Image(systemName: "checkmark.circle.fill").foregroundColor(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help(tr("Bring back", "戻す"))
                        Text(t.text).strikethrough().foregroundColor(.secondary).lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 12).padding(.vertical, 3)
                }
            }
        }
    }

    @ViewBuilder private var linearSection: some View {
        if model.hasLinearKey {
            sectionHeader("Linear" + (model.linear.isEmpty ? "" : "（\(model.linear.count)）"), open: $showLinear) {
                if model.linearLoading { ProgressView().controlSize(.small) }
                Button { model.refreshLinear(force: true) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help(tr("Refresh", "更新"))
            }
            if showLinear {
                if let e = model.linearError { note(e.message) }
                ForEach(model.linear) { issue in
                    LinearRow(issue: issue)
                }
                if model.linear.isEmpty && model.linearError == nil && !model.linearLoading {
                    note(tr("No open issues assigned to you.", "あなたの担当の開いた課題はありません。"))
                }
            }
        }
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
            Text(tr("Click ○ to finish", "○ を押すと完了")).font(.caption2).foregroundColor(.secondary)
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
    @State private var hover = false
    @State private var editingDue = false
    @State private var dueText = ""

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Button { model.change(["done", String(todo.id)]) } label: {
                Image(systemName: "circle").foregroundColor(dueColor ?? .secondary)
            }
            .buttonStyle(.borderless)
            .help(tr("Finish", "完了にする"))
            VStack(alignment: .leading, spacing: 2) {
                Text(todo.text).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    if let due = todo.due {
                        Label(due.label(today: Calendar.current.dateComponents([.year, .month, .day], from: Date())),
                              systemImage: "clock")
                            .foregroundColor(dueColor ?? .secondary)
                    }
                    if let src = todo.source { Text(src).foregroundColor(.secondary) }
                }
                .font(.caption)
            }
            Spacer(minLength: 4)
            if hover {
                HStack(spacing: 6) {
                    Button { model.change(["top", String(todo.id)]) } label: { Image(systemName: "arrow.up.to.line") }
                        .help(tr("Make it the next one", "一番上へ"))
                    Button { dueText = todo.dueKey?.replacingOccurrences(of: "T", with: " ") ?? ""; editingDue = true } label: {
                        Image(systemName: "calendar")
                    }
                    .help(tr("Set deadline", "期限を決める"))
                    .popover(isPresented: $editingDue, arrowEdge: .bottom) { dueEditor }
                    Button { model.change(["rm", String(todo.id)]) } label: { Image(systemName: "trash") }
                        .help(tr("Delete", "消す"))
                }
                .buttonStyle(.borderless)
                .foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 5)
        .background(hover ? Color.primary.opacity(0.06) : Color.clear)
        .onHover { hover = $0 }
    }

    private var dueColor: Color? {
        switch todo.dueState {
        case .overdue: return .red
        case .today: return .orange
        default: return nil
        }
    }

    private var dueEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(tr("12/20 15:00, tomorrow 9:00, fri", "12/20 15:00、明日 9時、金曜"), text: $dueText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
                .onSubmit { setDue(dueText) }
            HStack {
                ForEach([(tr("Today", "今日"), "today"), (tr("Tomorrow", "明日"), "tomorrow"), ("+3d", "+3d"), ("+1w", "+1w")], id: \.1) { item in
                    Button(item.0) { setDue(item.1) }
                }
                Spacer()
                Button(tr("None", "なし")) { setDue("none") }
            }
            .controlSize(.small)
        }
        .padding(10)
    }

    private func setDue(_ when: String) {
        let w = when.trimmingCharacters(in: .whitespaces)
        model.change(["due", String(todo.id), w.isEmpty ? "none" : w]) { ok in
            if ok { editingDue = false }
        }
    }
}

struct LinearRow: View {
    let issue: LinearIssue
    @State private var hover = false

    var body: some View {
        Button {
            if let u = URL(string: issue.url) { NSWorkspace.shared.open(u) }
        } label: {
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
        .background(hover ? Color.primary.opacity(0.06) : Color.clear)
        .onHover { hover = $0 }
        .help(tr("Open in Linear", "Linear で開く"))
    }
}
