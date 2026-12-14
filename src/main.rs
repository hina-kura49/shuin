use std::process::ExitCode;
use todobar::{Error, List, Store, Todo, data_dir, now};

const HELP: &str = "\
todobar - a to-do list in the macOS menu bar

Usage:
  todobar add [--top] [--from NAME] TEXT...   add a to-do (--top: make it the next one)
  todobar list [--all] [--json]                show open to-dos (--all: finished ones too)
  todobar done ID...                           mark as done
  todobar undo ID...                           mark as not done
  todobar edit ID TEXT...                      change the text
  todobar top ID                               move to the top (the next one)
  todobar rm ID...                             delete
  todobar clear                                delete every finished to-do
  todobar show                                 print the menu bar text
  todobar json                                 print the menu bar text and every to-do as JSON
  todobar path                                 print where the list is saved

The list is saved in ~/Library/Application Support/todobar/todos.json (set TODOBAR_DIR to change it).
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
            eprintln!("todobar: {e}");
            ExitCode::FAILURE
        }
    }
}

fn run(args: &[String]) -> Result<String, String> {
    let store = Store::new(data_dir());
    let (cmd, rest) = match args.split_first() {
        None => return Ok(HELP.trim_end().to_string()),
        Some((c, r)) => (c.as_str(), r),
    };
    let s = |e: Error| e.to_string();
    match cmd {
        "add" => {
            let mut top = false;
            let mut from = None;
            let mut words = vec![];
            let mut it = rest.iter();
            while let Some(a) = it.next() {
                match a.as_str() {
                    "--top" => top = true,
                    "--from" => from = Some(it.next().ok_or("--from needs a name")?.clone()),
                    "--" => {
                        words.extend(it.by_ref().cloned());
                    }
                    _ => words.push(a.clone()),
                }
            }
            let text = words.join(" ");
            let id = store
                .update(|l| l.add(&text, top, from, now()))
                .map_err(s)?;
            Ok(format!("added #{id}: {}", todobar::clean(&text)))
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
                        "{} #{} {}",
                        if t.done { "[x]" } else { "[ ]" },
                        t.id,
                        t.text
                    )
                })
                .collect::<Vec<_>>()
                .join("\n"))
        }
        "done" | "undo" => {
            let ids = ids(rest)?;
            let done = cmd == "done";
            store
                .update(|l| ids.iter().try_for_each(|&id| l.set_done(id, done, now())))
                .map_err(s)?;
            Ok(format!(
                "{} {}",
                if done { "done" } else { "reopened" },
                join_ids(&ids)
            ))
        }
        "edit" => {
            let (id, text) = rest.split_first().ok_or("usage: todobar edit ID TEXT...")?;
            let id = parse_id(id)?;
            let text = text.join(" ");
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
        "version" | "-V" | "--version" => Ok(format!("todobar {}", env!("CARGO_PKG_VERSION"))),
        other => Err(format!("unknown command '{other}' (see todobar help)")),
    }
}

/// What the menu bar app reads.
fn app_json(list: &List) -> String {
    serde_json::json!({
        "bar": list.bar_text(),
        "open": list.open_count(),
        "todos": list.todos,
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
        return Err("give at least one to-do ID (see todobar list)".into());
    }
    args.iter().map(|a| parse_id(a)).collect()
}

fn join_ids(ids: &[u64]) -> String {
    ids.iter()
        .map(|i| format!("#{i}"))
        .collect::<Vec<_>>()
        .join(", ")
}
