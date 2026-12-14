# todobar

[日本語](README.ja.md)

A to-do list in the macOS menu bar that you and Claude Code can both add to.

The menu bar shows how many to-dos are left, for example `☐ 3` (turn on **Show Next To-Do in Menu Bar** to see `☐ 3 · review the PR`).
Click it to see the list: click an item to finish it, hold ⌥ to move it to the top, and click a finished one to bring it back.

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

## Commands

| Command | What it does |
| --- | --- |
| `todobar add [--top] [--from NAME] TEXT...` | Add a to-do (`--top`: make it the next one) |
| `todobar list [--all] [--json]` | Show open to-dos (`--all`: finished ones too) |
| `todobar done ID...` / `undo ID...` | Finish / bring back |
| `todobar edit ID TEXT...` | Change the text |
| `todobar top ID` | Move to the top |
| `todobar rm ID...` | Delete |
| `todobar clear` | Delete every finished to-do |
| `todobar show` | Print the menu bar text |
| `todobar path` | Print where the list is saved |

The list is one JSON file, `~/Library/Application Support/todobar/todos.json` (set `TODOBAR_DIR` to move it).
Every change locks the file, so several Claude Code sessions can add at the same time.
Nothing is sent over the network.

## Development

```sh
cargo test && ./app/test.sh   # Rust and Swift tests
./app/build.sh                # target/TodoBar.app
```

The app (`app/main.swift`) runs the bundled CLI (`Contents/MacOS/todobar-cli`) every 3 seconds and on every click; all changes go through the CLI.

## License

MIT
