# Shuin（朱印）

[日本語](README.ja.md)

A keyboard-first board for your to-dos on macOS, in black and vermilion. You and Claude Code can both add to it. *Shuin* (朱印) is the red seal you stamp on what is done.

Tap **Command+Shift** (on their own) or press **⌃⇧T** anywhere: a window opens in the middle of the screen, like Raycast. Everything works from the keyboard, and Esc puts it away.

- `i` writes a new card right under the one you are on (at the top of an empty column) (In progress starts it). `@tomorrow 9:00` at the end sets a deadline (`12/20 15:00`, `fri`, `+3d`, `明日 15時` also work).
- A board like Linear, with the statuses you choose (`⌘,`), details, priority, repeats, sorting (`s`) and workspaces (`⇧Space` or `w` to switch, `i` there for a new one). `h` `j` `k` `l` move between cards, `Space` grabs a card and `h` `j` `k` `l` carry it, `f` finds, `Enter` opens a card, `x` finishes, `d` sets a deadline, `t` moves to the top, `⌘⌫` (twice, or `⌫⌫`) deletes.
- `⌘K` (or `:`) opens the command palette for everything else: Linear, settings, quitting.
- Overdue to-dos are marked; you get a notification when a deadline comes (9:00 for a deadline without a time).
- Your Linear issues are listed too (optional, read-only).
- Black at 90 %, with vermilion red as the one accent.

The first time it opens, a short tutorial lets you try every move on a board of sample cards (run it again from ⌘K → Tutorial). Press `?` in the window to see every key.

Tapping Command+Shift needs the Accessibility permission (Shuin asks on first launch); ⌃⇧T works without it. The menu bar count is optional (⌘K → Show in menu bar).

## Why

When Claude Code finishes a task, it often leaves something for you: a check to run, a reply to send, a follow-up for tomorrow.
Those notes get lost in the scrollback. shuin gives Claude Code one command to put them where you will see them.

## Install

Download `Shuin-macos-universal.dmg` from [Releases](https://github.com/hina-kura49/shuin/releases/latest), open it and drag Shuin to Applications (macOS 13 or later; signed with a Developer ID and notarized by Apple).

To build it yourself you need Rust and the Xcode Command Line Tools.

```sh
git clone https://github.com/hina-kura49/shuin
cd shuin
./app/build.sh --install     # builds Shuin.app, copies it to /Applications and launches it
cargo install --path .       # optional: the `shuin` command in ~/.cargo/bin
```

Shuin starts at login (turn it off from the menu).

## Let Claude Code add to-dos

Choose **Copy instructions for Claude Code** in the command palette (⌘K) and paste the text into your `CLAUDE.md` (for example `~/.claude/CLAUDE.md`).
The instructions tell it to run `shuin guide` once: a short guide written for AI agents (details, priority, repeats, columns, workspaces).
Claude Code will then run commands like this when it finds something for you to do:

```sh
shuin add --from claude "Check the staging deploy after lunch"
```

## Keyboard

Tap Command+Shift or press **⌃⇧T** anywhere to open the window. It starts in the list:

| Key | What it does |
| --- | --- |
| `j` / `k` (or ↓ / ↑) | Move down / up |
| `⌘K` or `:` | Command palette (j / k, Enter or a number; Esc goes back) |
| `f` (or `/`) | Find: type to filter, Enter goes back to the board on the first match, Esc on the board clears it |
| `h` / `l` (or ← / →) | Previous / next column (your columns, then Linear) |
| `Space` | Grab the selected card (it lifts off the board). Then `h` / `l` carry it to the previous / next column (To do ⇄ In progress ⇄ Done; press again to go on to the end) and `j` / `k` down / up in its column. Hold Space while moving and let go to drop, or tap Space to pick up and again to put down |
| `g` / `G` | First / last card in the column |
| Enter | Open the card: title, details, status, deadline, priority (a Linear issue opens in the browser) |
| `r` or `e` | Rename (edit the title) |
| `p` | Priority: `h` / `l` pick Urgent · High · Medium · Low · None and Enter, or `1`–`4` (`0`: none) |
| `x` | Finish the to-do (bring back a done one) |
| `d` | Set the deadline: `h` / `l` pick Today · Tomorrow · +3d · +1w · None and Enter sets it, or type a date (12/20 15:00, fri); Esc cancels |
| `w` | Switch workspaces (separate boards); also the name at the top left |
| `⇧Space` | Workspaces: `j` `k` and Enter switch, `i` makes a new one |
| `s` | Sort: as you arranged them, deadline, priority, newest, oldest, title (remembered) |
| `t` | Move to the top |
| `⌫` twice | Delete |
| `i` | New card under the selected one (Enter adds, Esc cancels) |
| `⌘,` | Statuses (the columns), also from "Statuses" in the top bar; by mouse or keys (`i` add, Enter rename, `t` kind, `J` `K` reorder, `⌫⌫` remove) |
| `⇧R` | Repeat: `h` / `l` pick None · Daily · Weekdays · Weekly · Monthly, Enter. Finishing it adds the next one, due at the next time |
| `⌘R` | Refresh |
| Tab | Input ↔ list |
| Esc | Leave a field; in the list, close the panel |

## Linear

Choose **Linear settings** in the command palette (⌘K) and paste a personal API key (Linear → Settings → Security & access → Personal API keys).
The key is kept in your login keychain and sent only to `api.linear.app`. Shuin shows your open assigned issues (started first, then by priority) and opens one in Linear when you click it. It never changes anything in Linear. Turn on **Only the current cycle** to narrow the list.

## Commands

| Command | What it does |
| --- | --- |
| `shuin add [--top] [--due WHEN] [--from NAME] TEXT...` | Add a to-do (`--top`: make it the next one) |
| `shuin priority ID urgent\|high\|medium\|low\|none` | Set the priority |
| `shuin note ID TEXT...` | Set the details (no TEXT removes them) |
| `shuin move ID STATUS` | Put it in a column (id or name) |
| `shuin repeat ID daily\|weekdays\|weekly\|monthly\|every:3\|none` | Repeat (also `add --repeat`); finishing it adds the next one |
| `shuin space` | The workspaces; `add NAME`, `rename NAME NEW`, `rm NAME [--force]`. Put `--space NAME` before any command to use that workspace |
| `shuin status` | The columns; `add NAME [--kind todo\|started\|done]`, `rename`, `rm`, `left`, `right`, `kind` |
| `shuin due ID WHEN` | Set the deadline (`none` removes it) |
| `shuin list [--all] [--json]` | Show open to-dos (`--all`: finished ones too) |
| `shuin done ID...` / `undo ID...` | Finish / bring back |
| `shuin edit ID TEXT...` | Change the text |
| `shuin top ID` | Move to the top |
| `shuin rm ID...` | Delete |
| `shuin clear` | Delete every finished to-do |
| `shuin show` | Print the menu bar text |
| `shuin json` | Print everything as JSON, with each deadline's state (`overdue` / `today` / `soon` / `later`) |
| `shuin remind` | Print the to-dos whose reminder is due, and mark them as reminded |
| `shuin path` | Print where the list is saved |

The list is one JSON file, `~/Library/Application Support/shuin/todos.json` (set `SHUIN_DIR` to move it).
Every change locks the file, so several Claude Code sessions can add at the same time.
Nothing is sent over the network.

## Development

```sh
cargo test && ./app/test.sh   # Rust and Swift tests
./app/build.sh                # target/Shuin.app (ad-hoc signed)
SIGN_IDENTITY="Developer ID Application: …" ./app/build.sh --install
                              # signed with your certificate: macOS keeps the Accessibility
                              # permission across rebuilds (an ad-hoc signature changes every build)
```

The app runs the bundled CLI (`Contents/MacOS/shuin-cli`) every 3 seconds and on every click; all changes go through the CLI.
`app/main.swift` is the menu bar item and reminders, `app/Panel.swift` the panel (SwiftUI), `app/Linear.swift` the Linear client, and `app/Model.swift` the parts tested by `app/test.sh`.

## License

MIT
