use std::process::{Command, Output};

struct Env {
    dir: std::path::PathBuf,
}

impl Env {
    fn new(name: &str) -> Self {
        let dir = std::env::temp_dir().join(format!("shuin-cli-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        Env { dir }
    }

    fn run(&self, args: &[&str]) -> Output {
        Command::new(env!("CARGO_BIN_EXE_shuin"))
            .args(args)
            .env("SHUIN_DIR", &self.dir)
            .output()
            .unwrap()
    }

    fn out(&self, args: &[&str]) -> String {
        let o = self.run(args);
        assert!(
            o.status.success(),
            "{args:?}: {}",
            String::from_utf8_lossy(&o.stderr)
        );
        String::from_utf8(o.stdout).unwrap().trim_end().to_string()
    }
}

impl Drop for Env {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}

#[test]
fn add_list_done_show() {
    let e = Env::new("basic");
    assert_eq!(e.out(&["show"]), "☑");
    assert_eq!(
        e.out(&["add", "write", "the", "README"]),
        "added #1: write the README"
    );
    assert_eq!(
        e.out(&["add", "--top", "--from", "claude", "fix CI"]),
        "added #2: fix CI"
    );
    assert_eq!(e.out(&["list"]), "[ ] #2 fix CI\n[ ] #1 write the README");
    assert_eq!(e.out(&["show"]), "☐ 2 · fix CI");
    assert_eq!(e.out(&["done", "#2"]), "done #2");
    assert_eq!(e.out(&["show"]), "☐ 1 · write the README");
    assert_eq!(
        e.out(&["list", "--all"]),
        "[x] #2 fix CI\n[ ] #1 write the README"
    );
    assert_eq!(e.out(&["clear"]), "deleted 1 finished to-do(s)");
    let json: serde_json::Value = serde_json::from_str(&e.out(&["json"])).unwrap();
    assert_eq!(json["open"], 1);
    assert_eq!(json["todos"][0]["text"], "write the README");
}

#[test]
fn errors_exit_non_zero_and_change_nothing() {
    let e = Env::new("errors");
    e.out(&["add", "a"]);
    let o = e.run(&["done", "1", "99"]);
    assert!(!o.status.success());
    assert!(String::from_utf8_lossy(&o.stderr).contains("no to-do with id 99"));
    // #1 was not marked done, because the whole change was rejected
    assert_eq!(e.out(&["show"]), "☐ 1 · a");
    assert!(!e.run(&["add", "  "]).status.success());
    assert!(!e.run(&["frobnicate"]).status.success());
}

#[test]
fn parallel_adds_keep_every_item() {
    let e = Env::new("parallel");
    let handles: Vec<_> = (0..16)
        .map(|i| {
            let dir = e.dir.clone();
            std::thread::spawn(move || {
                Command::new(env!("CARGO_BIN_EXE_shuin"))
                    .args(["add", &format!("item {i}")])
                    .env("SHUIN_DIR", dir)
                    .status()
                    .unwrap()
            })
        })
        .collect();
    for h in handles {
        assert!(h.join().unwrap().success());
    }
    assert_eq!(e.out(&["list"]).lines().count(), 16);
}

#[test]
fn deadlines() {
    let e = Env::new("due");
    let out = e.out(&["add", "--due", "2020-01-01 10:00", "old thing"]);
    assert_eq!(out, "added #1: old thing (due 2020-01-01 10:00)");
    e.out(&["add", "new thing"]);
    assert_eq!(e.out(&["due", "2", "2099-12-31"]), "#2 is due 2099-12-31");
    assert_eq!(
        e.out(&["list"]),
        "[ ] #1 old thing (due 2020-01-01 10:00)\n[ ] #2 new thing (due 2099-12-31)"
    );
    let json: serde_json::Value = serde_json::from_str(&e.out(&["json"])).unwrap();
    assert_eq!(json["overdue"], 1);
    assert_eq!(json["todos"][0]["due"], "2020-01-01T10:00");
    assert_eq!(json["todos"][0]["due_state"], "overdue");
    assert_eq!(json["todos"][1]["due_state"], "later");
    // too old to remind, so nothing is sent, but it is marked
    assert_eq!(e.out(&["remind"]), "[]");
    assert_eq!(e.out(&["due", "2", "none"]), "#2 has no deadline");
    assert!(!e.run(&["due", "2", "someday"]).status.success());
    assert_eq!(e.out(&["edit", "2", "--", "-renamed"]), "edited #2");
    assert!(e.out(&["list"]).contains("#2 -renamed"));
    assert_eq!(e.out(&["start", "2"]), "started #2");
    assert!(e.out(&["list"]).contains("[~] #2 -renamed"));
    let json: serde_json::Value = serde_json::from_str(&e.out(&["json"])).unwrap();
    assert_eq!(json["todos"][1]["doing"], true);
    assert_eq!(e.out(&["stop", "2"]), "back to to-do: #2");
    assert_eq!(e.out(&["swap", "1", "2"]), "swapped #1 and #2");
    assert_eq!(
        e.out(&["status", "add", "Review"]),
        "added the status Review (s1)"
    );
    assert_eq!(e.out(&["move", "1", "review"]), "moved #1 to Review");
    assert!(e.out(&["json"]).contains(r#""status":"s1""#));
    assert_eq!(
        e.out(&["note", "1", "--", "line one"]),
        "set the details of #1"
    );
    assert!(e.out(&["json"]).contains(r#""note":"line one""#));
    assert!(!e.run(&["status", "rm", "done"]).status.success());
    assert_eq!(
        e.out(&["status", "rm", "Review"]),
        "removed the status Review"
    );
    assert!(e.out(&["list"]).starts_with("[ ] #2"));
    assert!(!e.run(&["swap", "1"]).status.success());
}

#[test]
fn repeat_and_guide() {
    let e = Env::new("repeat");
    assert!(e.out(&["guide"]).contains("shuin add --from claude"));
    assert_eq!(
        e.out(&["add", "--repeat", "毎週", "weekly review"]),
        "added #1: weekly review"
    );
    assert_eq!(e.out(&["done", "1"]), "done #1 (next: #2)");
    assert_eq!(e.out(&["list"]).matches("weekly review").count(), 1);
    let json: serde_json::Value = serde_json::from_str(&e.out(&["json"])).unwrap();
    let next = json["todos"]
        .as_array()
        .unwrap()
        .iter()
        .find(|t| t["id"] == 2)
        .unwrap()
        .clone();
    assert_eq!(next["repeat"], "weekly");
    assert!(next["due"].is_string());
    assert!(!e.run(&["repeat", "2", "sometimes"]).status.success());
    assert_eq!(e.out(&["repeat", "2", "none"]), "#2 does not repeat");
    e.out(&["add", "third"]);
    e.out(&["add", "--after", "2", "under two"]);
    let list = e.out(&["list"]);
    assert!(
        list.find("under two").unwrap() < list.find("third").unwrap(),
        "{list}"
    );
    assert!(!e.run(&["add", "--after", "99", "x"]).status.success());
}
