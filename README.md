# todobar

[日本語](README.ja.md)

A to-do list in the macOS menu bar that you and Claude Code can both add to.

The menu bar shows how many to-dos are left, for example `☐ 3` (turn on **Show Next To-Do in Menu Bar** to see `☐ 3 · review the PR`).
Click it to open the panel:

- Add a to-do, with a deadline if you like (`12/20 15:00`, `tomorrow 9:00`, `fri`, `+3d`, `明日 15時`).
- Click ○ to finish one. Hover a row to move it to the top, set its deadline or delete it.
- Overdue to-dos turn red and to-dos due today orange. You get a notification when a deadline comes (at 9:00 for a deadline without a time).
- See the Linear issues assigned to you (optional, read-only).
- Choose in ⚙ what the menu bar shows: the overdue count (`!1`, on by default), the due-today count (`⏰2`), the next to-do, the Linear issue count (`L 4`).

## Why

When Claude Code finishes a task, it often leaves something for you: a check to run, a reply to send, a follow-up for tomorrow.
Those notes get lost in the scrollback. todobar gives Claude Code one command to put them where you will see them.

## Install

Requires macOS 13 or later, Rust and the Xcode Command Line Tools.

```sh
git clone https://github.com/hina-kura49/todobar
cd todobar
./app/build.sh --install     # builds TodoBar.app, copies it to /Applications and launches it
cargo install --path .       # optional: the `todobar` command in ~/.cargo/bin
```

TodoBar starts at login (turn it off from the menu).

## Let Claude Code add to-dos

Choose **Copy Instructions for Claude Code** in the menu and paste the text into your `CLAUDE.md` (for example `~/.claude/CLAUDE.md`).
Claude Code will then run commands like this when it finds something for you to do:

```sh
todobar add --from claude "Check the staging deploy after lunch"
```

## Keyboard

Press **⌃⇧T** anywhere to open the panel. It starts in the list:

| Key | What it does |
| --- | --- |
| `j` / `k` (or ↓ / ↑) | Move down / up |
| `h` / `l` (or ← / →) | Jump to the previous / next section (to-dos, done, Linear) |
| `g` / `G` | First / last row |
| `x`, Enter or Space | Finish the to-do (bring back a done one, open a Linear issue) |
| `d` | Set the deadline (type it, Enter; Esc cancels) |
| `e` | Edit the text |
| `t` | Move to the top |
| `⌫` twice | Delete |
| `a` | Add a to-do |
| `v` | Show or hide the done ones |
| `r` | Refresh |
| Tab / Shift-Tab | Add field → deadline field → list |
| Esc | Leave a field; in the list, close the panel |

## Linear

Choose **Connect Linear…** in ⚙ and paste a personal API key (Linear → Settings → Security & access → Personal API keys).
The key is kept in your login keychain and sent only to `api.linear.app`. TodoBar shows your open assigned issues (started first, then by priority) and opens one in Linear when you click it. It never changes anything in Linear. Turn on **Only the current cycle** to narrow the list.

## Commands

| Command | What it does |
| --- | --- |
| `todobar add [--top] [--due WHEN] [--from NAME] TEXT...` | Add a to-do (`--top`: make it the next one) |
| `todobar due ID WHEN` | Set the deadline (`none` removes it) |
| `todobar list [--all] [--json]` | Show open to-dos (`--all`: finished ones too) |
| `todobar done ID...` / `undo ID...` | Finish / bring back |
| `todobar edit ID TEXT...` | Change the text |
| `todobar top ID` | Move to the top |
| `todobar rm ID...` | Delete |
| `todobar clear` | Delete every finished to-do |
| `todobar show` | Print the menu bar text |
| `todobar json` | Print everything as JSON, with each deadline's state (`overdue` / `today` / `soon` / `later`) |
| `todobar remind` | Print the to-dos whose reminder is due, and mark them as reminded |
| `todobar path` | Print where the list is saved |

The list is one JSON file, `~/Library/Application Support/todobar/todos.json` (set `TODOBAR_DIR` to move it).
Every change locks the file, so several Claude Code sessions can add at the same time.
Nothing is sent over the network.

## Development

```sh
cargo test && ./app/test.sh   # Rust and Swift tests
./app/build.sh                # target/TodoBar.app
```

The app runs the bundled CLI (`Contents/MacOS/todobar-cli`) every 3 seconds and on every click; all changes go through the CLI.
`app/main.swift` is the menu bar item and reminders, `app/Panel.swift` the panel (SwiftUI), `app/Linear.swift` the Linear client, and `app/Model.swift` the parts tested by `app/test.sh`.

## License

MIT
