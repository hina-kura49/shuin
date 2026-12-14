use std::process::{Command, Output};

struct Env {
    dir: std::path::PathBuf,
}

impl Env {
    fn new(name: &str) -> Self {
        let dir = std::env::temp_dir().join(format!("todobar-cli-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        Env { dir }
    }

    fn run(&self, args: &[&str]) -> Output {
        Command::new(env!("CARGO_BIN_EXE_todobar"))
            .args(args)
            .env("TODOBAR_DIR", &self.dir)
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
                Command::new(env!("CARGO_BIN_EXE_todobar"))
                    .args(["add", &format!("item {i}")])
                    .env("TODOBAR_DIR", dir)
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
