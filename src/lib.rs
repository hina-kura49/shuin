//! shuin: a small to-do list kept in one JSON file, shown in the macOS menu bar.
//!
//! The list lives in `~/Library/Application Support/shuin/todos.json` (or `$SHUIN_DIR/todos.json`).
//! Every change takes an exclusive lock on `todos.lock`, reads the file, changes it and writes it back
//! through a temporary file and a rename, so several Claude Code sessions can add items at the same time.

pub mod due;

use due::{Due, Now, Repeat};
use serde::{Deserialize, Serialize};
use std::fs::{self, File, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

/// The longest text the menu bar shows for the next item, in characters.
pub const BAR_TEXT_MAX: usize = 24;
/// Reminders older than this are dropped instead of sent.
pub const REMINDER_MAX_AGE_HOURS: i64 = 12;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Todo {
    pub id: u64,
    pub text: String,
    #[serde(default)]
    pub done: bool,
    /// Started but not finished (the "In progress" column).
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub doing: bool,
    /// Unix seconds.
    pub created: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub done_at: Option<u64>,
    /// Who added it, for example "claude" (free text, optional).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub source: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub due: Option<Due>,
    /// The deadline (its key) that a reminder was already sent for.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub notified: Option<String>,
    /// The column (a status id) chosen for it. None: worked out from `done` / `doing`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub status: Option<String>,
    /// Details, any length and any number of lines.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub note: Option<String>,
    /// How urgent, as in Linear: 1 urgent, 2 high, 3 medium, 4 low. 0 (left out): none.
    #[serde(default, skip_serializing_if = "is_zero")]
    pub priority: u8,
    /// How it repeats (daily, weekdays, weekly, monthly, every:N). Finishing it makes the next one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub repeat: Option<String>,
}

fn is_zero(n: &u8) -> bool {
    *n == 0
}

/// "urgent" / "high" / "medium" / "low" / "none" (also 1–4 and 0, and 緊急・高・中・低・なし).
pub fn parse_priority(s: &str) -> Option<u8> {
    match s.trim().to_lowercase().as_str() {
        "0" | "none" | "no" | "なし" => Some(0),
        "1" | "urgent" | "u" | "緊急" | "至急" => Some(1),
        "2" | "high" | "h" | "高" | "高い" => Some(2),
        "3" | "medium" | "med" | "m" | "中" => Some(3),
        "4" | "low" | "l" | "低" | "低い" => Some(4),
        _ => None,
    }
}

pub fn priority_name(p: u8) -> &'static str {
    match p {
        1 => "urgent",
        2 => "high",
        3 => "medium",
        4 => "low",
        _ => "none",
    }
}

/// What a status means: not started, started, or finished. A to-do in a `Done` status is done.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    Todo,
    Started,
    Done,
}

impl Kind {
    pub fn parse(s: &str) -> Option<Kind> {
        match s.to_lowercase().as_str() {
            "todo" | "unstarted" | "backlog" => Some(Kind::Todo),
            "started" | "doing" | "progress" => Some(Kind::Started),
            "done" | "completed" | "finished" => Some(Kind::Done),
            _ => None,
        }
    }
}

/// A column on the board.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Status {
    pub id: String,
    pub name: String,
    pub kind: Kind,
}

/// To do · In progress · Done, used until the statuses are changed.
pub fn default_statuses() -> Vec<Status> {
    [
        ("todo", "To do", Kind::Todo),
        ("doing", "In progress", Kind::Started),
        ("done", "Done", Kind::Done),
    ]
    .into_iter()
    .map(|(id, name, kind)| Status {
        id: id.into(),
        name: name.into(),
        kind,
    })
    .collect()
}

/// The whole file. Open items keep their order in `todos`; the first open item is "next".
#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
pub struct List {
    #[serde(default = "one")]
    pub next_id: u64,
    #[serde(default)]
    pub todos: Vec<Todo>,
    /// The board's columns, in order. Empty: the default three.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub statuses: Vec<Status>,
}

fn one() -> u64 {
    1
}

#[derive(Debug, PartialEq)]
pub enum Error {
    NotFound(u64),
    Empty,
    Io(String),
    Corrupt(String),
    /// A status that does not exist, or a change to the statuses that is not allowed.
    Status(String),
}

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Error::NotFound(id) => write!(f, "no to-do with id {id}"),
            Error::Empty => write!(f, "the text is empty"),
            Error::Io(e) | Error::Status(e) => write!(f, "{e}"),
            Error::Corrupt(e) => write!(
                f,
                "todos.json is not valid ({e}); fix or move it and try again"
            ),
        }
    }
}

pub fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

impl List {
    pub fn open(&self) -> impl Iterator<Item = &Todo> {
        self.todos.iter().filter(|t| !t.done)
    }

    pub fn open_count(&self) -> usize {
        self.open().count()
    }

    /// Add an item at the end (or at the top with `top`) and return its id.
    pub fn add(
        &mut self,
        text: &str,
        top: bool,
        source: Option<String>,
        at: u64,
    ) -> Result<u64, Error> {
        let text = clean(text);
        if text.is_empty() {
            return Err(Error::Empty);
        }
        let id = self
            .next_id
            .max(self.todos.iter().map(|t| t.id + 1).max().unwrap_or(1));
        self.next_id = id + 1;
        let todo = Todo {
            id,
            text,
            done: false,
            doing: false,
            created: at,
            done_at: None,
            source,
            due: None,
            notified: None,
            status: None,
            note: None,
            priority: 0,
            repeat: None,
        };
        if top {
            self.todos.insert(0, todo);
        } else {
            self.todos.push(todo);
        }
        Ok(id)
    }

    fn find(&mut self, id: u64) -> Result<&mut Todo, Error> {
        self.todos
            .iter_mut()
            .find(|t| t.id == id)
            .ok_or(Error::NotFound(id))
    }

    /// Mark done (or not). Finishing a repeating to-do adds the next one; its id is returned.
    pub fn set_done(&mut self, id: u64, done: bool, at: u64) -> Result<Option<u64>, Error> {
        let was = self.find(id)?.done;
        let t = self.find(id)?;
        t.done = done;
        t.done_at = done.then_some(at);
        t.status = None;
        if done {
            t.doing = false;
        }
        Ok(if done && !was {
            self.spawn_next(id, Now::local())?
        } else {
            None
        })
    }

    /// Set how a to-do repeats (None stops it).
    pub fn set_repeat(&mut self, id: u64, repeat: Option<Repeat>) -> Result<(), Error> {
        self.find(id)?.repeat = repeat.map(|r| r.key());
        Ok(())
    }

    /// After a repeating to-do is finished: add the next one (same text, details, priority, who
    /// added it, column of the first To do), due at the next time. The finished one stops repeating,
    /// so undoing and finishing it again does not make two.
    pub fn spawn_next(&mut self, id: u64, now: Now) -> Result<Option<u64>, Error> {
        let t = self.find(id)?.clone();
        let Some(rule) = t
            .repeat
            .as_deref()
            .map(Repeat::parse)
            .transpose()
            .ok()
            .flatten()
            .flatten()
        else {
            return Ok(None);
        };
        self.find(id)?.repeat = None;
        let next = rule.next(t.due, now.date);
        let new = self.add(&t.text, false, t.source.clone(), crate::now())?;
        let n = self.find(new)?;
        n.due = Some(next);
        n.note = t.note.clone();
        n.priority = t.priority;
        n.repeat = Some(rule.key());
        Ok(Some(new))
    }

    /// Move to "In progress" (`true`) or back to "To do" (`false`). Either way it is no longer done.
    pub fn set_doing(&mut self, id: u64, doing: bool) -> Result<(), Error> {
        let t = self.find(id)?;
        t.doing = doing;
        t.done = false;
        t.done_at = None;
        t.status = None;
        Ok(())
    }

    pub fn edit(&mut self, id: u64, text: &str) -> Result<(), Error> {
        let text = clean(text);
        if text.is_empty() {
            return Err(Error::Empty);
        }
        self.find(id)?.text = text;
        Ok(())
    }

    /// Set the details (None or blank removes them). Line breaks are kept.
    pub fn set_note(&mut self, id: u64, note: Option<&str>) -> Result<(), Error> {
        let note = note
            .map(str::trim)
            .filter(|n| !n.is_empty())
            .map(String::from);
        self.find(id)?.note = note;
        Ok(())
    }

    pub fn set_priority(&mut self, id: u64, priority: u8) -> Result<(), Error> {
        self.find(id)?.priority = priority.min(4);
        Ok(())
    }

    // MARK: statuses (the board's columns)

    /// The columns, in order (the default three when none were set).
    pub fn statuses(&self) -> Vec<Status> {
        if self.statuses.is_empty() {
            default_statuses()
        } else {
            self.statuses.clone()
        }
    }

    /// The status a to-do is in: the one chosen for it, or else the first of its kind.
    pub fn status_of(&self, t: &Todo) -> Status {
        let all = self.statuses();
        if let Some(s) = t
            .status
            .as_ref()
            .and_then(|id| all.iter().find(|s| &s.id == id))
            .filter(|s| (s.kind == Kind::Done) == t.done)
        {
            return s.clone();
        }
        let kind = if t.done {
            Kind::Done
        } else if t.doing {
            Kind::Started
        } else {
            Kind::Todo
        };
        all.iter()
            .find(|s| s.kind == kind)
            .or_else(|| all.iter().find(|s| s.kind == Kind::Todo))
            .cloned()
            .unwrap_or_else(|| default_statuses().remove(0))
    }

    /// Find a status by id or by name (any case).
    pub fn find_status(&self, key: &str) -> Result<Status, Error> {
        let k = key.trim().to_lowercase();
        self.statuses()
            .into_iter()
            .find(|s| s.id == key || s.name.to_lowercase() == k)
            .ok_or_else(|| Error::Status(format!("no status '{key}' (see shuin status)")))
    }

    /// Put a to-do in a column. Moving into a Done status finishes it; out of one reopens it.
    pub fn set_status(&mut self, id: u64, key: &str, at: u64) -> Result<Status, Error> {
        let st = self.find_status(key)?;
        let t = self.find(id)?;
        let done = st.kind == Kind::Done;
        if done != t.done {
            t.done_at = done.then_some(at);
        }
        let was = t.done;
        t.done = done;
        t.doing = st.kind == Kind::Started;
        t.status = Some(st.id.clone());
        if done && !was {
            self.spawn_next(id, Now::local())?;
        }
        Ok(st)
    }

    /// Add a column (after the last one of the same kind) and return it.
    pub fn add_status(&mut self, name: &str, kind: Kind) -> Result<Status, Error> {
        let name = clean(name);
        if name.is_empty() {
            return Err(Error::Empty);
        }
        let mut all = self.statuses();
        if all
            .iter()
            .any(|s| s.name.to_lowercase() == name.to_lowercase())
        {
            return Err(Error::Status(format!("there is already a status '{name}'")));
        }
        let id = (1..)
            .map(|n| format!("s{n}"))
            .find(|id| all.iter().all(|s| &s.id != id))
            .unwrap_or_default();
        let st = Status { id, name, kind };
        let at = all
            .iter()
            .rposition(|s| s.kind == kind)
            .map(|i| i + 1)
            .unwrap_or(match kind {
                Kind::Todo => 0,
                _ => all.len(),
            });
        all.insert(at, st.clone());
        self.statuses = all;
        Ok(st)
    }

    pub fn rename_status(&mut self, key: &str, name: &str) -> Result<Status, Error> {
        let name = clean(name);
        if name.is_empty() {
            return Err(Error::Empty);
        }
        let id = self.find_status(key)?.id;
        let mut all = self.statuses();
        let s = all.iter_mut().find(|s| s.id == id).expect("found above");
        s.name = name;
        let out = s.clone();
        self.statuses = all;
        Ok(out)
    }

    /// Remove a column. Its to-dos go to the first other column of the same kind (or To do).
    /// There must always be at least one To do and one Done column.
    pub fn remove_status(&mut self, key: &str) -> Result<Status, Error> {
        let st = self.find_status(key)?;
        let mut all = self.statuses();
        if st.kind != Kind::Started && all.iter().filter(|s| s.kind == st.kind).count() == 1 {
            return Err(Error::Status(format!(
                "'{}' is the only {} status; add another first",
                st.name,
                if st.kind == Kind::Done {
                    "done"
                } else {
                    "to-do"
                }
            )));
        }
        all.retain(|s| s.id != st.id);
        self.statuses = all;
        for t in self
            .todos
            .iter_mut()
            .filter(|t| t.status.as_deref() == Some(&st.id))
        {
            t.status = None;
            if st.kind == Kind::Started && !self.statuses.iter().any(|s| s.kind == Kind::Started) {
                t.doing = false;
            }
        }
        Ok(st)
    }

    /// Change what a column means. Its to-dos follow (a Done column finishes them).
    /// There must always be at least one To do and one Done column.
    pub fn set_status_kind(&mut self, key: &str, kind: Kind, at: u64) -> Result<Status, Error> {
        let st = self.find_status(key)?;
        let mut all = self.statuses();
        if st.kind != kind
            && st.kind != Kind::Started
            && all.iter().filter(|s| s.kind == st.kind).count() == 1
        {
            return Err(Error::Status(format!(
                "'{}' is the only {} status; add another first",
                st.name,
                if st.kind == Kind::Done {
                    "done"
                } else {
                    "to-do"
                }
            )));
        }
        // the to-dos in it now, worked out before its meaning changes
        let ids: Vec<u64> = self
            .todos
            .iter()
            .filter(|t| self.status_of(t).id == st.id)
            .map(|t| t.id)
            .collect();
        let s = all.iter_mut().find(|s| s.id == st.id).expect("found above");
        s.kind = kind;
        let out = s.clone();
        self.statuses = all;
        for id in ids {
            self.set_status(id, &out.id, at)?;
        }
        Ok(out)
    }

    /// Move a column left (-1) or right (+1).
    pub fn move_status(&mut self, key: &str, dir: i32) -> Result<(), Error> {
        let id = self.find_status(key)?.id;
        let mut all = self.statuses();
        let i = all.iter().position(|s| s.id == id).expect("found above");
        let j = i as i64 + dir as i64;
        if j < 0 || j as usize >= all.len() {
            return Ok(());
        }
        all.swap(i, j as usize);
        self.statuses = all;
        Ok(())
    }

    pub fn set_due(&mut self, id: u64, due: Option<Due>) -> Result<(), Error> {
        let t = self.find(id)?;
        t.due = due;
        t.notified = None;
        Ok(())
    }

    /// Open to-dos whose reminder time has come and that were not reminded yet. Marks them as reminded.
    /// Reminders older than `REMINDER_MAX_AGE_HOURS` are marked without being returned, so a Mac that
    /// was off for a week does not get a pile of old reminders.
    pub fn take_reminders(&mut self, now: Now) -> Vec<Todo> {
        let now_dt = now.date.to_datetime(now.time);
        let oldest = now_dt
            .checked_sub(jiff::ToSpan::hours(REMINDER_MAX_AGE_HOURS))
            .unwrap_or(now_dt);
        let mut out = vec![];
        for t in self.todos.iter_mut().filter(|t| !t.done) {
            let Some(due) = t.due else { continue };
            let key = due.key();
            if t.notified.as_deref() == Some(key.as_str()) || due.notify_at() > now_dt {
                continue;
            }
            t.notified = Some(key);
            if due.notify_at() >= oldest {
                out.push(t.clone());
            }
        }
        out
    }

    pub fn remove(&mut self, id: u64) -> Result<Todo, Error> {
        let i = self
            .todos
            .iter()
            .position(|t| t.id == id)
            .ok_or(Error::NotFound(id))?;
        Ok(self.todos.remove(i))
    }

    /// Move an item to the top, so it becomes the next one.
    pub fn top(&mut self, id: u64) -> Result<(), Error> {
        let t = self.remove(id)?;
        self.todos.insert(0, t);
        Ok(())
    }

    /// Put an item right after another one (a new card under the selected one).
    pub fn place_after(&mut self, id: u64, after: u64) -> Result<(), Error> {
        if id == after {
            return Ok(());
        }
        self.find(after)?;
        let t = self.remove(id)?;
        let i = self
            .todos
            .iter()
            .position(|t| t.id == after)
            .ok_or(Error::NotFound(after))?;
        self.todos.insert(i + 1, t);
        Ok(())
    }

    /// Swap the places of two items (reordering a column on the board).
    pub fn swap(&mut self, a: u64, b: u64) -> Result<(), Error> {
        let i = self
            .todos
            .iter()
            .position(|t| t.id == a)
            .ok_or(Error::NotFound(a))?;
        let j = self
            .todos
            .iter()
            .position(|t| t.id == b)
            .ok_or(Error::NotFound(b))?;
        self.todos.swap(i, j);
        Ok(())
    }

    /// Remove every finished item and return how many were removed.
    pub fn clear_done(&mut self) -> usize {
        let before = self.todos.len();
        self.todos.retain(|t| !t.done);
        before - self.todos.len()
    }

    /// The menu bar text: "☐ 3 · next item" when there is something to do, "☑" when not.
    pub fn bar_text(&self) -> String {
        let n = self.open_count();
        match self.open().next() {
            None => "☑".to_string(),
            Some(t) => format!("☐ {n} · {}", truncate(&t.text, BAR_TEXT_MAX)),
        }
    }
}

/// One line, trimmed, with runs of whitespace collapsed.
pub fn clean(text: &str) -> String {
    text.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// At most `max` characters, ending in "…" when cut.
pub fn truncate(text: &str, max: usize) -> String {
    if text.chars().count() <= max {
        return text.to_string();
    }
    let mut s: String = text.chars().take(max.saturating_sub(1)).collect();
    s.push('…');
    s
}

/// The workspace everyone uses unless they choose another. Its list is `todos.json` in the data
/// directory itself, so lists made before workspaces existed are simply the main one.
pub const MAIN_SPACE: &str = "main";

/// A workspace name made safe as a directory name, or an error.
pub fn space_name(name: &str) -> Result<String, Error> {
    let n = clean(name).replace(['/', ':', '\\'], "-");
    if n.is_empty() || n == "." || n == ".." || n.starts_with('.') {
        return Err(Error::Status(format!(
            "'{name}' cannot be a workspace name"
        )));
    }
    Ok(n)
}

/// The directory of a workspace's list: the data directory for the main one, `spaces/NAME` for others.
pub fn space_dir(base: &Path, name: &str) -> Result<PathBuf, Error> {
    if name.is_empty() || name == MAIN_SPACE {
        return Ok(base.to_path_buf());
    }
    Ok(base.join("spaces").join(space_name(name)?))
}

/// Every workspace: the main one first, then the others by name.
pub fn spaces(base: &Path) -> Vec<String> {
    let mut out: Vec<String> = fs::read_dir(base.join("spaces"))
        .map(|rd| {
            rd.filter_map(|e| e.ok())
                .filter(|e| e.path().is_dir())
                .filter_map(|e| e.file_name().into_string().ok())
                .filter(|n| !n.starts_with('.'))
                .collect()
        })
        .unwrap_or_default();
    out.sort();
    out.insert(0, MAIN_SPACE.to_string());
    out
}

/// Where the list lives.
pub fn data_dir() -> PathBuf {
    // SHUIN_DIR (TODOBAR_DIR still works: the app was called TodoBar before)
    for var in ["SHUIN_DIR", "TODOBAR_DIR"] {
        if let Some(d) = std::env::var_os(var).filter(|d| !d.is_empty()) {
            return PathBuf::from(d);
        }
    }
    let home = std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."));
    let support = home.join("Library/Application Support");
    let dir = support.join("shuin");
    // move the list over from the TodoBar days, once
    let old = support.join("todobar");
    if !dir.exists() && old.is_dir() {
        let _ = fs::rename(&old, &dir);
    }
    dir
}

pub struct Store {
    dir: PathBuf,
}

impl Store {
    pub fn new(dir: impl Into<PathBuf>) -> Self {
        Store { dir: dir.into() }
    }

    pub fn file(&self) -> PathBuf {
        self.dir.join("todos.json")
    }

    /// Read the list without locking (a missing file is an empty list).
    pub fn load(&self) -> Result<List, Error> {
        read(&self.file())
    }

    /// Lock, read, change, write. The change's result is returned; nothing is written if it fails.
    pub fn update<T>(
        &self,
        change: impl FnOnce(&mut List) -> Result<T, Error>,
    ) -> Result<T, Error> {
        fs::create_dir_all(&self.dir).map_err(io)?;
        let lock = OpenOptions::new()
            .create(true)
            .truncate(false)
            .write(true)
            .open(self.dir.join("todos.lock"))
            .map_err(io)?;
        lock.lock().map_err(io)?;
        let mut list = read(&self.file())?;
        let out = change(&mut list)?;
        write(&self.file(), &list)?;
        Ok(out)
    }
}

fn io(e: std::io::Error) -> Error {
    Error::Io(e.to_string())
}

fn read(path: &Path) -> Result<List, Error> {
    match fs::read_to_string(path) {
        Ok(s) if s.trim().is_empty() => Ok(List {
            next_id: 1,
            ..List::default()
        }),
        Ok(s) => serde_json::from_str(&s).map_err(|e| Error::Corrupt(e.to_string())),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(List {
            next_id: 1,
            ..List::default()
        }),
        Err(e) => Err(io(e)),
    }
}

fn write(path: &Path, list: &List) -> Result<(), Error> {
    let tmp = path.with_extension("json.tmp");
    let mut f = File::create(&tmp).map_err(io)?;
    let mut body = serde_json::to_string_pretty(list).map_err(|e| Error::Io(e.to_string()))?;
    body.push('\n');
    f.write_all(body.as_bytes()).map_err(io)?;
    f.sync_all().map_err(io)?;
    fs::rename(&tmp, path).map_err(io)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn list() -> List {
        List {
            next_id: 1,
            todos: vec![],
            statuses: vec![],
        }
    }

    #[test]
    fn add_appends_and_top_inserts_first() {
        let mut l = list();
        assert_eq!(l.add("a", false, None, 10), Ok(1));
        assert_eq!(l.add("b", false, None, 11), Ok(2));
        assert_eq!(l.add("c", true, Some("claude".into()), 12), Ok(3));
        let texts: Vec<_> = l.todos.iter().map(|t| t.text.as_str()).collect();
        assert_eq!(texts, ["c", "a", "b"]);
        assert_eq!(l.todos[0].source.as_deref(), Some("claude"));
    }

    #[test]
    fn add_rejects_empty_and_collapses_whitespace() {
        let mut l = list();
        assert_eq!(l.add("   \n ", false, None, 0), Err(Error::Empty));
        l.add("  fix\n the   bug ", false, None, 0).unwrap();
        assert_eq!(l.todos[0].text, "fix the bug");
    }

    #[test]
    fn ids_never_repeat_after_remove() {
        let mut l = list();
        l.add("a", false, None, 0).unwrap();
        l.add("b", false, None, 0).unwrap();
        l.remove(2).unwrap();
        assert_eq!(l.add("c", false, None, 0), Ok(3));
    }

    #[test]
    fn ids_stay_unique_when_next_id_is_behind() {
        let mut l: List =
            serde_json::from_str(r#"{"todos":[{"id":7,"text":"x","created":0}]}"#).unwrap();
        assert_eq!(l.add("y", false, None, 0), Ok(8));
    }

    #[test]
    fn done_undo_and_unknown_id() {
        let mut l = list();
        l.add("a", false, None, 0).unwrap();
        l.set_done(1, true, 50).unwrap();
        assert!(l.todos[0].done);
        assert_eq!(l.todos[0].done_at, Some(50));
        l.set_done(1, false, 60).unwrap();
        assert_eq!(l.todos[0].done_at, None);
        assert_eq!(l.set_done(9, true, 0), Err(Error::NotFound(9)));
    }

    #[test]
    fn doing_and_done_exclude_each_other() {
        let mut l = list();
        l.add("a", false, None, 0).unwrap();
        l.set_doing(1, true).unwrap();
        assert!(l.todos[0].doing && !l.todos[0].done);
        l.set_done(1, true, 5).unwrap();
        assert!(!l.todos[0].doing && l.todos[0].done);
        l.set_doing(1, true).unwrap();
        assert!(l.todos[0].doing && !l.todos[0].done && l.todos[0].done_at.is_none());
        l.set_doing(1, false).unwrap();
        assert!(!l.todos[0].doing && !l.todos[0].done);
    }

    #[test]
    fn statuses_default_and_derived() {
        let mut l = list();
        l.add("a", false, None, 0).unwrap();
        assert_eq!(l.statuses().len(), 3);
        assert_eq!(l.status_of(&l.todos[0]).id, "todo");
        l.set_doing(1, true).unwrap();
        assert_eq!(l.status_of(&l.todos[0]).id, "doing");
        l.set_done(1, true, 5).unwrap();
        assert_eq!(l.status_of(&l.todos[0]).id, "done");
    }

    #[test]
    fn custom_statuses() {
        let mut l = list();
        l.add("a", false, None, 0).unwrap();
        let review = l.add_status("Review", Kind::Started).unwrap();
        let ids: Vec<_> = l.statuses().into_iter().map(|s| s.id).collect();
        assert_eq!(ids, ["todo", "doing", &review.id, "done"]);
        let st = l.set_status(1, "review", 7).unwrap();
        assert_eq!(st.id, review.id);
        assert!(l.todos[0].doing && !l.todos[0].done);
        assert_eq!(l.status_of(&l.todos[0]).name, "Review");
        l.set_status(1, "Done", 9).unwrap();
        assert!(l.todos[0].done && l.todos[0].done_at == Some(9));
        l.set_status(1, "Review", 10).unwrap();
        l.rename_status("Review", "Check").unwrap();
        assert_eq!(l.status_of(&l.todos[0]).name, "Check");
        l.move_status("Check", -1).unwrap();
        assert_eq!(l.statuses()[1].name, "Check");
        l.remove_status("Check").unwrap();
        assert_eq!(l.status_of(&l.todos[0]).id, "doing");
        assert!(l.remove_status("todo").is_err() && l.remove_status("done").is_err());
        assert!(l.add_status("Done", Kind::Done).is_err());
        assert!(l.set_status(1, "nope", 0).is_err());
        l.remove_status("doing").unwrap();
        assert_eq!(l.status_of(&l.todos[0]).id, "todo");
        let later = l.add_status("Later", Kind::Todo).unwrap();
        l.set_status(1, &later.id, 0).unwrap();
        l.set_status_kind(&later.id, Kind::Done, 3).unwrap();
        assert!(l.todos[0].done && l.status_of(&l.todos[0]).id == later.id);
        assert!(l.set_status_kind("todo", Kind::Done, 0).is_err());
    }

    #[test]
    fn repeating_makes_the_next_one() {
        let mut l = list();
        l.add("water plants", false, Some("me".into()), 0).unwrap();
        l.set_repeat(1, Repeat::parse("weekly").unwrap()).unwrap();
        l.set_priority(1, 2).unwrap();
        let next = l.set_done(1, true, 5).unwrap().expect("a next one");
        let n = l.todos.iter().find(|t| t.id == next).unwrap();
        assert_eq!(
            (n.text.as_str(), n.priority, n.repeat.as_deref(), n.done),
            ("water plants", 2, Some("weekly"), false)
        );
        assert!(n.due.is_some());
        assert_eq!(l.todos[0].repeat, None, "the finished one stops repeating");
        l.set_done(1, false, 6).unwrap();
        assert_eq!(l.set_done(1, true, 7).unwrap(), None, "no second copy");
        // moving into a Done column also makes the next one
        l.set_repeat(next, Repeat::parse("daily").unwrap()).unwrap();
        l.set_status(next, "done", 8).unwrap();
        assert_eq!(l.todos.len(), 3);
    }

    #[test]
    fn place_after_puts_it_under() {
        let mut l = list();
        for t in ["a", "b", "c"] {
            l.add(t, false, None, 0).unwrap();
        }
        let d = l.add("d", false, None, 0).unwrap();
        l.place_after(d, 1).unwrap();
        let order: Vec<&str> = l.todos.iter().map(|t| t.text.as_str()).collect();
        assert_eq!(order, ["a", "d", "b", "c"]);
        assert_eq!(l.place_after(d, 99), Err(Error::NotFound(99)));
    }

    #[test]
    fn priorities() {
        let mut l = list();
        l.add("a", false, None, 0).unwrap();
        assert_eq!(l.todos[0].priority, 0);
        l.set_priority(1, parse_priority("緊急").unwrap()).unwrap();
        assert_eq!(l.todos[0].priority, 1);
        assert_eq!(parse_priority("low"), Some(4));
        assert_eq!(parse_priority("nope"), None);
        assert_eq!(priority_name(2), "high");
    }

    #[test]
    fn workspaces() {
        let dir = std::env::temp_dir().join(format!("shuin-spaces-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        assert_eq!(space_dir(&dir, "main").unwrap(), dir);
        assert_eq!(space_dir(&dir, "").unwrap(), dir);
        assert_eq!(space_dir(&dir, "仕事").unwrap(), dir.join("spaces/仕事"));
        assert_eq!(space_name("a/b").unwrap(), "a-b");
        assert!(space_name("..").is_err() && space_name("  ").is_err());
        fs::create_dir_all(dir.join("spaces/仕事")).unwrap();
        fs::create_dir_all(dir.join("spaces/個人")).unwrap();
        assert_eq!(spaces(&dir), ["main", "仕事", "個人"]);
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn notes() {
        let mut l = list();
        l.add("a", false, None, 0).unwrap();
        l.set_note(1, Some("line 1\nline 2 ")).unwrap();
        assert_eq!(l.todos[0].note.as_deref(), Some("line 1\nline 2"));
        l.set_note(1, Some("  ")).unwrap();
        assert_eq!(l.todos[0].note, None);
    }

    #[test]
    fn swap_reorders_and_checks_ids() {
        let mut l = list();
        for t in ["a", "b", "c"] {
            l.add(t, false, None, 0).unwrap();
        }
        l.swap(1, 3).unwrap();
        let texts: Vec<_> = l.todos.iter().map(|t| t.text.as_str()).collect();
        assert_eq!(texts, ["c", "b", "a"]);
        assert_eq!(l.swap(1, 9), Err(Error::NotFound(9)));
    }

    #[test]
    fn top_and_clear_done() {
        let mut l = list();
        for t in ["a", "b", "c"] {
            l.add(t, false, None, 0).unwrap();
        }
        l.top(3).unwrap();
        assert_eq!(l.todos[0].text, "c");
        l.set_done(1, true, 0).unwrap();
        assert_eq!(l.clear_done(), 1);
        assert_eq!(l.todos.len(), 2);
    }

    #[test]
    fn bar_text_shows_count_and_next_open_item() {
        let mut l = list();
        assert_eq!(l.bar_text(), "☑");
        l.add("first", false, None, 0).unwrap();
        l.add("second", false, None, 0).unwrap();
        l.set_done(1, true, 0).unwrap();
        assert_eq!(l.bar_text(), "☐ 1 · second");
    }

    #[test]
    fn reminders_fire_once_and_skip_old_ones() {
        use jiff::civil::date;
        let mut l = list();
        let now = Now::at(date(2026, 12, 14).at(15, 0, 0, 0));
        for (text, key) in [
            ("due now", "2026-12-14T15:00"),
            ("date only, 9:00 today", "2026-12-14"),
            ("later", "2026-12-14T16:00"),
            ("last week", "2026-12-07T10:00"),
        ] {
            let id = l.add(text, false, None, 0).unwrap();
            l.set_due(id, Due::parse_key(key)).unwrap();
        }
        let id = l.add("done already", false, None, 0).unwrap();
        l.set_due(id, Due::parse_key("2026-12-14T14:00")).unwrap();
        l.set_done(id, true, 0).unwrap();
        let got: Vec<_> = l.take_reminders(now).into_iter().map(|t| t.text).collect();
        assert_eq!(got, ["due now", "date only, 9:00 today"]);
        assert!(l.take_reminders(now).is_empty());
        // changing the deadline allows a new reminder
        l.set_due(1, Due::parse_key("2026-12-14T15:00")).unwrap();
        assert_eq!(l.take_reminders(now).len(), 1);
    }

    #[test]
    fn truncate_counts_characters_not_bytes() {
        assert_eq!(truncate("短い", 5), "短い");
        assert_eq!(truncate("あいうえおかきくけこ", 5), "あいうえ…");
    }

    #[test]
    fn store_round_trip_and_missing_file() {
        let dir = std::env::temp_dir().join(format!("shuin-test-{}-{}", std::process::id(), now()));
        let s = Store::new(&dir);
        assert_eq!(s.load().unwrap().todos.len(), 0);
        s.update(|l| l.add("hello", false, None, 1)).unwrap();
        assert_eq!(s.load().unwrap().todos[0].text, "hello");
        // a failed change writes nothing
        assert!(s.update(|l| l.set_done(42, true, 0)).is_err());
        assert_eq!(s.load().unwrap().todos.len(), 1);
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn corrupt_file_is_an_error_not_an_empty_list() {
        let dir = std::env::temp_dir().join(format!("shuin-bad-{}-{}", std::process::id(), now()));
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("todos.json"), "{not json").unwrap();
        let s = Store::new(&dir);
        assert!(matches!(
            s.update(|l| l.add("x", false, None, 0)),
            Err(Error::Corrupt(_))
        ));
        assert_eq!(
            fs::read_to_string(dir.join("todos.json")).unwrap(),
            "{not json"
        );
        fs::remove_dir_all(&dir).unwrap();
    }
}
