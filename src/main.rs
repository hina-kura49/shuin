use shuin::due::{self, Now, Repeat};
use shuin::{
    Error, Kind, List, MAIN_SPACE, Store, Todo, data_dir, now, parse_priority, priority_name,
    space_dir, space_name, spaces,
};
use std::process::ExitCode;

const HELP: &str = "\
shuin - a to-do list in the macOS menu bar

Usage (add --space NAME before the command to use another workspace; main by default):
  shuin add [--top | --after ID] [--due WHEN] [--priority P] [--repeat R] [--from NAME] TEXT...
                                               add a to-do (--top: make it the next one;
                                               --after: right under that one)
  shuin list [--all] [--json]                show open to-dos (--all: finished ones too)
  shuin done ID...                           mark as done
  shuin undo ID...                           mark as not done
  shuin start ID...                          move to In progress
  shuin stop ID...                           move back to To do
  shuin move ID STATUS                       put it in a column (a status id or name)
  shuin edit ID TEXT...                      change the text
  shuin note ID [TEXT...]                    set the details (several lines are fine;
                                               no TEXT removes them)
  shuin due ID WHEN                          set the deadline (WHEN: none to remove it)
  shuin priority ID P                        set how urgent: urgent, high, medium, low or none
  shuin repeat ID R                          repeat it: daily, weekdays, weekly, monthly,
                                               every:3 (every 3 days) or none. Finishing it adds the next one
  shuin top ID                               move to the top (the next one)
  shuin swap ID OTHER                        swap the places of two to-dos
  shuin rm ID...                             delete
  shuin clear                                delete every finished to-do
  shuin show                                 print the menu bar text
  shuin json                                 print the menu bar text and every to-do as JSON
  shuin remind                               print (as JSON) the to-dos whose reminder is due now,
                                               and mark them as reminded
  shuin path                                 print where the list is saved
  shuin guide                                how to use Shuin, written for AI agents

  shuin space                                list the workspaces (separate boards)
  shuin space add NAME                       add a workspace
  shuin space rename NAME NEW                rename a workspace
  shuin space rm NAME [--force]              remove a workspace (--force: with its to-dos)

  shuin status                               list the board's columns
  shuin status add NAME [--kind todo|started|done]
                                               add a column (default kind: started)
  shuin status rename STATUS NAME            rename a column
  shuin status rm STATUS                     remove a column (its to-dos move to one of the
                                               same kind)
  shuin status left|right STATUS             move a column
  shuin status kind STATUS todo|started|done change what a column means

WHEN is a date, a time or both: 2026-12-20 15:00, 12/20, tomorrow 9:00, fri, +3d, 15:00,
or in Japanese: 明日 15時, 金曜, 12月20日. A deadline without a time is reminded at 9:00 that day.

The list is saved in ~/Library/Application Support/shuin/todos.json (set SHUIN_DIR to change it).
";

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match run(&args) {
        Ok(out) => {
            if !out.is_empty() {
                println!("{out}");
            }
            ExitCode::SUCCESS
        }
        Err(e) => {
            eprintln!("shuin: {e}");
            ExitCode::FAILURE
        }
    }
}

fn run(args: &[String]) -> Result<String, String> {
    // --space NAME (before the command) or SHUIN_SPACE picks the workspace; main by default
    let (space, args) = match args {
        [flag, name, rest @ ..] if flag == "--space" => (name.clone(), rest),
        _ => (
            std::env::var("SHUIN_SPACE")
                .or_else(|_| std::env::var("TODOBAR_SPACE"))
                .unwrap_or_default(),
            args,
        ),
    };
    let base = data_dir();
    let store = Store::new(space_dir(&base, &space).map_err(|e| e.to_string())?);
    let (cmd, rest) = match args.split_first() {
        None => return Ok(HELP.trim_end().to_string()),
        Some((c, r)) => (c.as_str(), r),
    };
    let s = |e: Error| e.to_string();
    match cmd {
        "add" => {
            let mut top = false;
            let mut from = None;
            let mut due_arg = None;
            let mut priority = 0;
            let mut repeat = None;
            let mut after = None;
            let mut words = vec![];
            let mut it = rest.iter();
            while let Some(a) = it.next() {
                match a.as_str() {
                    "--top" => top = true,
                    "--after" => after = Some(parse_id(it.next().ok_or("--after needs an ID")?)?),
                    "--from" => from = Some(it.next().ok_or("--from needs a name")?.clone()),
                    "--repeat" | "-r" => {
                        let r = it
                            .next()
                            .ok_or("--repeat needs daily, weekdays, weekly or monthly")?;
                        repeat = Repeat::parse(r)?;
                    }
                    "--priority" | "-p" => {
                        let p = it
                            .next()
                            .ok_or("--priority needs urgent, high, medium or low")?;
                        priority = parse_priority(p).ok_or(format!("'{p}' is not a priority"))?;
                    }
                    "--due" => {
                        due_arg = Some(it.next().ok_or("--due needs a date or time")?.clone())
                    }
                    "--" => {
                        words.extend(it.by_ref().cloned());
                    }
                    _ => words.push(a.clone()),
                }
            }
            let text = words.join(" ");
            let due = match due_arg {
                Some(w) => due::parse(&w, Now::local())?,
                None => None,
            };
            let id = store
                .update(|l| {
                    let id = l.add(&text, top, from, now())?;
                    l.set_due(id, due)?;
                    l.set_priority(id, priority)?;
                    l.set_repeat(id, repeat)?;
                    if let Some(a) = after {
                        l.place_after(id, a)?;
                    }
                    Ok(id)
                })
                .map_err(s)?;
            Ok(format!(
                "added #{id}: {}{}",
                shuin::clean(&text),
                due_suffix(due)
            ))
        }
        "due" => {
            let (id, when) = rest.split_first().ok_or("usage: shuin due ID WHEN")?;
            let id = parse_id(id)?;
            let due = due::parse(&when.join(" "), Now::local())?;
            store.update(|l| l.set_due(id, due)).map_err(s)?;
            Ok(match due {
                Some(d) => format!("#{id} is due {}", d.display()),
                None => format!("#{id} has no deadline"),
            })
        }
        "repeat" => {
            let [id, rule @ ..] = rest else {
                return Err(
                    "usage: shuin repeat ID daily|weekdays|weekly|monthly|\"every 3 days\"|none"
                        .into(),
                );
            };
            let id = parse_id(id)?;
            let r = Repeat::parse(&rule.join(" "))?;
            store.update(|l| l.set_repeat(id, r)).map_err(s)?;
            Ok(match r {
                Some(r) => format!("#{id} repeats: {}", r.key()),
                None => format!("#{id} does not repeat"),
            })
        }
        "priority" | "prio" => {
            let [id, p] = rest else {
                return Err("usage: shuin priority ID urgent|high|medium|low|none".into());
            };
            let id = parse_id(id)?;
            let p = parse_priority(p).ok_or(format!("'{p}' is not a priority"))?;
            store.update(|l| l.set_priority(id, p)).map_err(s)?;
            Ok(format!("#{id} priority: {}", priority_name(p)))
        }
        "remind" => {
            let got = store
                .update(|l| Ok(l.take_reminders(Now::local())))
                .map_err(s)?;
            serde_json::to_string(&got).map_err(|e| e.to_string())
        }
        "list" | "ls" => {
            let all = rest.iter().any(|a| a == "--all" || a == "-a");
            let json = rest.iter().any(|a| a == "--json");
            let list = store.load().map_err(s)?;
            let items: Vec<&Todo> = list.todos.iter().filter(|t| all || !t.done).collect();
            if json {
                return serde_json::to_string_pretty(&items).map_err(|e| e.to_string());
            }
            if items.is_empty() {
                return Ok("nothing to do".into());
            }
            Ok(items
                .iter()
                .map(|t| {
                    format!(
                        "{} #{} {}{}",
                        if t.done {
                            "[x]"
                        } else if t.doing {
                            "[~]"
                        } else {
                            "[ ]"
                        },
                        t.id,
                        t.text,
                        due_suffix(t.due)
                    )
                })
                .collect::<Vec<_>>()
                .join("\n"))
        }
        "done" | "undo" => {
            let ids = ids(rest)?;
            let done = cmd == "done";
            let next: Vec<u64> = store
                .update(|l| {
                    let mut next = vec![];
                    for &id in &ids {
                        next.extend(l.set_done(id, done, now())?);
                    }
                    Ok(next)
                })
                .map_err(s)?;
            let mut out = format!(
                "{} {}",
                if done { "done" } else { "reopened" },
                join_ids(&ids)
            );
            if !next.is_empty() {
                out += &format!(" (next: {})", join_ids(&next));
            }
            Ok(out)
        }
        "start" | "stop" => {
            let ids = ids(rest)?;
            let doing = cmd == "start";
            store
                .update(|l| ids.iter().try_for_each(|&id| l.set_doing(id, doing)))
                .map_err(s)?;
            Ok(format!(
                "{} {}",
                if doing { "started" } else { "back to to-do:" },
                join_ids(&ids)
            ))
        }
        "move" => {
            let [id, key @ ..] = rest else {
                return Err("usage: shuin move ID STATUS".into());
            };
            let id = parse_id(id)?;
            let st = store
                .update(|l| l.set_status(id, &key.join(" "), now()))
                .map_err(s)?;
            Ok(format!("moved #{id} to {}", st.name))
        }
        "note" => {
            let (id, text) = rest.split_first().ok_or("usage: shuin note ID [TEXT...]")?;
            let id = parse_id(id)?;
            let text = text
                .strip_prefix(&["--".to_string()][..])
                .unwrap_or(text)
                .join(" ");
            store.update(|l| l.set_note(id, Some(&text))).map_err(s)?;
            Ok(if text.trim().is_empty() {
                format!("removed the details of #{id}")
            } else {
                format!("set the details of #{id}")
            })
        }
        "status" | "statuses" => status_cmd(&store, rest),
        "space" | "spaces" => space_cmd(&base, rest),
        "edit" => {
            let (id, text) = rest.split_first().ok_or("usage: shuin edit ID TEXT...")?;
            let id = parse_id(id)?;
            let text = text
                .strip_prefix(&["--".to_string()][..])
                .unwrap_or(text)
                .join(" ");
            store.update(|l| l.edit(id, &text)).map_err(s)?;
            Ok(format!("edited #{id}"))
        }
        "top" => {
            let ids = ids(rest)?;
            // the first ID given ends up on top
            store
                .update(|l| ids.iter().rev().try_for_each(|&id| l.top(id)))
                .map_err(s)?;
            Ok(format!("moved {} to the top", join_ids(&ids)))
        }
        "swap" => {
            let ids = ids(rest)?;
            let [a, b] = ids[..] else {
                return Err("usage: shuin swap ID OTHER".into());
            };
            store.update(|l| l.swap(a, b)).map_err(s)?;
            Ok(format!("swapped #{a} and #{b}"))
        }
        "rm" | "remove" | "delete" => {
            let ids = ids(rest)?;
            store
                .update(|l| ids.iter().try_for_each(|&id| l.remove(id).map(|_| ())))
                .map_err(s)?;
            Ok(format!("deleted {}", join_ids(&ids)))
        }
        "clear" => {
            let n = store.update(|l| Ok(l.clear_done())).map_err(s)?;
            Ok(format!("deleted {n} finished to-do(s)"))
        }
        "show" => Ok(store.load().map_err(s)?.bar_text()),
        "json" => {
            let list = store.load().map_err(s)?;
            Ok(app_json(&list))
        }
        "path" => Ok(store.file().display().to_string()),
        "help" | "-h" | "--help" => Ok(HELP.trim_end().to_string()),
        "guide" => Ok(include_str!("guide.md").trim_end().to_string()),
        "version" | "-V" | "--version" => Ok(format!("shuin {}", env!("CARGO_PKG_VERSION"))),
        other => Err(format!("unknown command '{other}' (see shuin help)")),
    }
}

fn space_cmd(base: &std::path::Path, rest: &[String]) -> Result<String, String> {
    let s = |e: Error| e.to_string();
    let usage = "usage: shuin space [add NAME | rename NAME NEW | rm NAME]";
    match rest {
        [] => Ok(spaces(base).join("\n")),
        [cmd, name @ ..] if cmd == "add" && !name.is_empty() => {
            let name = space_name(&name.join(" ")).map_err(s)?;
            let dir = space_dir(base, &name).map_err(s)?;
            if name == MAIN_SPACE || dir.exists() {
                return Err(format!("there is already a workspace '{name}'"));
            }
            std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
            Ok(format!("added the workspace {name}"))
        }
        [cmd, old, new] if cmd == "rename" => {
            if old == MAIN_SPACE || new == MAIN_SPACE {
                return Err("the main workspace cannot be renamed".into());
            }
            let from = space_dir(base, old).map_err(s)?;
            let to = space_dir(base, new).map_err(s)?;
            if !from.is_dir() {
                return Err(format!("no workspace '{old}'"));
            }
            if to.exists() {
                return Err(format!("there is already a workspace '{new}'"));
            }
            std::fs::rename(&from, &to).map_err(|e| e.to_string())?;
            Ok(format!("renamed {old} to {new}"))
        }
        [cmd, name, force @ ..] if cmd == "rm" || cmd == "remove" => {
            if name == MAIN_SPACE {
                return Err("the main workspace cannot be removed".into());
            }
            let dir = space_dir(base, name).map_err(s)?;
            if !dir.is_dir() {
                return Err(format!("no workspace '{name}'"));
            }
            let n = Store::new(&dir).load().map_err(s)?.todos.len();
            if n > 0 && !force.iter().any(|f| f == "--force") {
                return Err(format!(
                    "'{name}' has {n} to-do(s); add --force to remove it with them"
                ));
            }
            std::fs::remove_dir_all(&dir).map_err(|e| e.to_string())?;
            Ok(format!("removed the workspace {name}"))
        }
        _ => Err(usage.into()),
    }
}

fn status_cmd(store: &Store, rest: &[String]) -> Result<String, String> {
    let s = |e: Error| e.to_string();
    let usage = "usage: shuin status [add NAME [--kind KIND] | rename STATUS NAME | rm STATUS | left STATUS | right STATUS | kind STATUS KIND]";
    let Some((sub, args)) = rest.split_first() else {
        let list = store.load().map_err(s)?;
        return Ok(list
            .statuses()
            .iter()
            .map(|st| {
                let kind = match st.kind {
                    Kind::Todo => "todo",
                    Kind::Started => "started",
                    Kind::Done => "done",
                };
                format!("{:<8} {:<8} {}", st.id, kind, st.name)
            })
            .collect::<Vec<_>>()
            .join("\n"));
    };
    match sub.as_str() {
        "add" => {
            let mut kind = Kind::Started;
            let mut words = vec![];
            let mut it = args.iter();
            while let Some(a) = it.next() {
                if a == "--kind" {
                    let k = it.next().ok_or("--kind needs todo, started or done")?;
                    kind = Kind::parse(k).ok_or(format!("'{k}' is not todo, started or done"))?;
                } else {
                    words.push(a.as_str());
                }
            }
            let st = store
                .update(|l| l.add_status(&words.join(" "), kind))
                .map_err(s)?;
            Ok(format!("added the status {} ({})", st.name, st.id))
        }
        "rename" => {
            let [key, name @ ..] = args else {
                return Err(usage.into());
            };
            let st = store
                .update(|l| l.rename_status(key, &name.join(" ")))
                .map_err(s)?;
            Ok(format!("renamed {} to {}", st.id, st.name))
        }
        "rm" | "remove" => {
            let key = args.join(" ");
            let st = store.update(|l| l.remove_status(&key)).map_err(s)?;
            Ok(format!("removed the status {}", st.name))
        }
        "kind" => {
            let [key, k] = args else {
                return Err(usage.into());
            };
            let kind = Kind::parse(k).ok_or(format!("'{k}' is not todo, started or done"))?;
            let st = store
                .update(|l| l.set_status_kind(key, kind, now()))
                .map_err(s)?;
            Ok(format!("{} is now a {k} status", st.name))
        }
        "left" | "right" => {
            let key = args.join(" ");
            let dir = if sub == "left" { -1 } else { 1 };
            store.update(|l| l.move_status(&key, dir)).map_err(s)?;
            Ok(format!("moved {key} {sub}"))
        }
        _ => Err(usage.into()),
    }
}

/// " (due 2026-12-20 15:00)", or nothing.
fn due_suffix(due: Option<due::Due>) -> String {
    due.map(|d| format!(" (due {})", d.display()))
        .unwrap_or_default()
}

/// What the menu bar app (and other tools, such as a Raycast extension) read.
/// Every to-do gets `due_state` (overdue / today / soon / later) worked out from the current time.
fn app_json(list: &List) -> String {
    let now = Now::local();
    let todos: Vec<serde_json::Value> = list
        .todos
        .iter()
        .map(|t| {
            let mut v = serde_json::to_value(t).unwrap_or_default();
            if let Some(obj) = v.as_object_mut() {
                obj.insert("status".into(), list.status_of(t).id.into());
            }
            if let (Some(d), Some(obj)) = (t.due, v.as_object_mut()) {
                obj.insert(
                    "due_state".into(),
                    serde_json::to_value(d.state(now)).unwrap_or_default(),
                );
            }
            v
        })
        .collect();
    let count = |st: due::DueState| {
        list.open()
            .filter(|t| t.due.map(|d| d.state(now)) == Some(st))
            .count()
    };
    serde_json::json!({
        "bar": list.bar_text(),
        "open": list.open_count(),
        "overdue": count(due::DueState::Overdue),
        "today": count(due::DueState::Today),
        "todos": todos,
        "statuses": list.statuses(),
    })
    .to_string()
}

fn parse_id(a: &str) -> Result<u64, String> {
    a.trim_start_matches('#')
        .parse()
        .map_err(|_| format!("'{a}' is not a to-do ID"))
}

fn ids(args: &[String]) -> Result<Vec<u64>, String> {
    if args.is_empty() {
        return Err("give at least one to-do ID (see shuin list)".into());
    }
    args.iter().map(|a| parse_id(a)).collect()
}

fn join_ids(ids: &[u64]) -> String {
    ids.iter()
        .map(|i| format!("#{i}"))
        .collect::<Vec<_>>()
        .join(", ")
}
