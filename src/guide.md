# Shuin — guide for AI agents

Shuin is the user's to-do board on macOS. They see it in a window (⌘⇧) as a board like Linear:
columns (statuses) with cards. You change it with the `shuin` command; the window updates by itself.
Add things the user has to do later. Do not add your own steps, and do not finish or delete what the
user added unless they ask.

## The usual commands

    shuin add --from claude "what to do"          add a card to To do
    shuin add --from claude --top "..."           make it the next one
    shuin add --from claude --due "fri 15:00" "..."   with a real deadline only
    shuin list                                    see the open cards (#ID, [ ] to do, [~] in progress)
    shuin done ID                                 finish a card you added and finished

Write each card short, on one line, so it says what to do: `Reply to the review on PR #12`, not
`PR stuff`. Check `shuin list` first and do not add the same thing twice.

## More

    shuin note ID "details"        a longer description (several lines are fine; no text removes it)
    shuin due ID "tomorrow 9:00"   deadline (none removes it). Also 12/20, fri, +3d, 明日 15時
    shuin priority ID high         urgent, high, medium, low or none
    shuin repeat ID weekly         daily, weekdays, weekly, monthly, every:3, none.
                                   Finishing it adds the next one, due at the next time
    shuin start ID / stop ID       move to In progress / back to To do
    shuin move ID "Review"         put it in a column (a status id or name; see `shuin status`)
    shuin edit ID "new text"       change the text
    shuin top ID                   move to the top
    shuin json                     everything, as JSON (for reading the board exactly)

Workspaces are separate boards (work, home, ...): `shuin space` lists them, and `--space NAME`
before any command uses one (`shuin --space work add ...`). Without it, the user's main board.

`shuin help` lists every command.
