//! todobar: a small to-do list kept in one JSON file, shown in the macOS menu bar.
//!
//! The list lives in `~/Library/Application Support/todobar/todos.json` (or `$TODOBAR_DIR/todos.json`).
//! Every change takes an exclusive lock on `todos.lock`, reads the file, changes it and writes it back
//! through a temporary file and a rename, so several Claude Code sessions can add items at the same time.

pub mod due;

use due::{Due, Now};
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
}

/// The whole file. Open items keep their order in `todos`; the first open item is "next".
#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
pub struct List {
    #[serde(default = "one")]
    pub next_id: u64,
    #[serde(default)]
    pub todos: Vec<Todo>,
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
}

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Error::NotFound(id) => write!(f, "no to-do with id {id}"),
            Error::Empty => write!(f, "the text is empty"),
            Error::Io(e) => write!(f, "{e}"),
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

    pub fn set_done(&mut self, id: u64, done: bool, at: u64) -> Result<(), Error> {
        let t = self.find(id)?;
        t.done = done;
        t.done_at = done.then_some(at);
        if done {
            t.doing = false;
        }
        Ok(())
    }

    /// Move to "In progress" (`true`) or back to "To do" (`false`). Either way it is no longer done.
    pub fn set_doing(&mut self, id: u64, doing: bool) -> Result<(), Error> {
        let t = self.find(id)?;
        t.doing = doing;
        t.done = false;
        t.done_at = None;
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

/// Where the list lives.
pub fn data_dir() -> PathBuf {
    if let Some(d) = std::env::var_os("TODOBAR_DIR").filter(|d| !d.is_empty()) {
        return PathBuf::from(d);
    }
    let home = std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."));
    home.join("Library/Application Support/todobar")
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
            todos: vec![],
        }),
        Ok(s) => serde_json::from_str(&s).map_err(|e| Error::Corrupt(e.to_string())),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(List {
            next_id: 1,
            todos: vec![],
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
        let dir =
            std::env::temp_dir().join(format!("todobar-test-{}-{}", std::process::id(), now()));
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
        let dir =
            std::env::temp_dir().join(format!("todobar-bad-{}-{}", std::process::id(), now()));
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
