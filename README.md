# todobar

[日本語](README.ja.md)

A keyboard-first to-do list for macOS that you and Claude Code can both add to.

Tap **Command+Shift** (on their own) or press **⌃⇧T** anywhere: a window opens in the middle of the screen, like Raycast. Everything works from the keyboard, and Esc puts it away.

- `n` writes a new card in the column you are on (In progress starts it). `@tomorrow 9:00` at the end sets a deadline (`12/20 15:00`, `fri`, `+3d`, `明日 15時` also work).
- A board like Linear: To do · In progress · Done · Linear. `h` `j` `k` `l` move between cards, `Space` grabs a card and `h` `j` `k` `l` carry it, `f` finds, `Enter` opens a card, `x` finishes, `d` sets a deadline, `t` moves to the top, `⌫⌫` deletes.
- `⌘K` (or `:`) opens the command palette for everything else: Linear, settings, quitting.
- Overdue to-dos are marked; you get a notification when a deadline comes (9:00 for a deadline without a time).
- Your Linear issues are listed too (optional, read-only).
- Black and white with one accent, in light and dark mode.

Tapping Command+Shift needs the Accessibility permission (TodoBar asks on first launch); ⌃⇧T works without it. The menu bar count is optional (⌘K → Show in menu bar).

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

Choose **Copy instructions for Claude Code** in the command palette (⌘K) and paste the text into your `CLAUDE.md` (for example `~/.claude/CLAUDE.md`).
Claude Code will then run commands like this when it finds something for you to do:

```sh
todobar add --from claude "Check the staging deploy after lunch"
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
| `e` | Edit the title |
| `p` | Priority: `h` / `l` pick Urgent · High · Medium · Low · None and Enter, or `1`–`4` (`0`: none) |
| `x` | Finish the to-do (bring back a done one) |
| `d` | Set the deadline: `h` / `l` pick Today · Tomorrow · +3d · +1w · None and Enter sets it, or type a date (12/20 15:00, fri); Esc cancels |
| `w` | Switch workspaces (separate boards); also the name at the top left |
| `⇧Space` | Make a new workspace |
| `s` | Sort: as you arranged them, deadline, priority, newest, oldest, title (remembered) |
| `t` | Move to the top |
| `⌫` twice | Delete |
| `n` | New card in this column (Enter adds, Esc cancels) |
| `⌘,` | Statuses (the columns), also from "Statuses" in the top bar; by mouse or keys (`n` add, Enter rename, `t` kind, `J` `K` reorder, `⌫⌫` remove) |
| `r` | Repeat: `h` / `l` pick None · Daily · Weekdays · Weekly · Monthly, Enter. Finishing it adds the next one, due at the next time |
| `⌘R` | Refresh |
| Tab | Input ↔ list |
| Esc | Leave a field; in the list, close the panel |

## Linear

Choose **Linear settings** in the command palette (⌘K) and paste a personal API key (Linear → Settings → Security & access → Personal API keys).
The key is kept in your login keychain and sent only to `api.linear.app`. TodoBar shows your open assigned issues (started first, then by priority) and opens one in Linear when you click it. It never changes anything in Linear. Turn on **Only the current cycle** to narrow the list.

## Commands

| Command | What it does |
| --- | --- |
| `todobar add [--top] [--due WHEN] [--from NAME] TEXT...` | Add a to-do (`--top`: make it the next one) |
| `todobar priority ID urgent\|high\|medium\|low\|none` | Set the priority |
| `todobar note ID TEXT...` | Set the details (no TEXT removes them) |
| `todobar move ID STATUS` | Put it in a column (id or name) |
| `todobar repeat ID daily\|weekdays\|weekly\|monthly\|every:3\|none` | Repeat (also `add --repeat`); finishing it adds the next one |
| `todobar space` | The workspaces; `add NAME`, `rename NAME NEW`, `rm NAME [--force]`. Put `--space NAME` before any command to use that workspace |
| `todobar status` | The columns; `add NAME [--kind todo\|started\|done]`, `rename`, `rm`, `left`, `right`, `kind` |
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
./app/build.sh                # target/TodoBar.app (ad-hoc signed)
SIGN_IDENTITY="Developer ID Application: …" ./app/build.sh --install
                              # signed with your certificate: macOS keeps the Accessibility
                              # permission across rebuilds (an ad-hoc signature changes every build)
```

The app runs the bundled CLI (`Contents/MacOS/todobar-cli`) every 3 seconds and on every click; all changes go through the CLI.
`app/main.swift` is the menu bar item and reminders, `app/Panel.swift` the panel (SwiftUI), `app/Linear.swift` the Linear client, and `app/Model.swift` the parts tested by `app/test.sh`.

## License

MIT
