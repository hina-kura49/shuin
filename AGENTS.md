# Shuin — notes for AI agents

## Using Shuin as the user's to-do list

Run `shuin guide` (or `/Applications/Shuin.app/Contents/MacOS/shuin-cli guide`). It explains how to add,
finish and organise cards, written for agents. `shuin help` lists every command.

## Working on this repository

- `src/` is the Rust CLI and the list file (`src/lib.rs`, deadlines and repeats in `src/due.rs`,
  the guide above in `src/guide.md`). `cargo fmt`, `cargo clippy --all-targets -- -D warnings`,
  `cargo test` must pass.
- `app/` is the macOS app (Swift, no Xcode project). `app/Model.swift` holds the parts without AppKit
  and is tested by `./app/test.sh`; `./app/build.sh --install` builds and installs it.
- The app only reads and changes the list through the CLI (`shuin json` and the other commands).
- Code, comments, commits and docs are in English; the app's text is in English and Japanese (`tr`).
