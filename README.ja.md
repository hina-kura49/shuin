# todobar

[English](README.md)

Mac のメニューバーに出る ToDo です。自分でも、Claude Code からも足せます。

メニューバーには、残りの件数が出ます（例: `☐ 3`）。メニューの **メニューバーに次の 1 件も出す** をオンにすると `☐ 3 · PR を見る` のように出ます。
押すと一覧が出ます。項目を押すと完了、⌥ を押しながらだと一番上へ。終えたものを押すと戻せます。

## なぜ

Claude Code は作業を終えたとき、「あとで確かめて」「返事を送って」「明日の続き」など、こちらがやることを残しがちです。
それは画面の上に流れて忘れます。todobar は、それを目に入る場所に置くコマンドを Claude Code に渡します。

## 入れ方

macOS 13 以降、Rust と Xcode Command Line Tools が要ります。

```sh
git clone https://github.com/hina-kura49/todobar
cd todobar
./app/build.sh --install     # TodoBar.app を作り、/Applications に入れて起動
cargo install --path .       # 任意: ~/.cargo/bin に todobar コマンドを入れる
```

ログイン時に自動で起動します（メニューから切れます）。

## Claude Code に足してもらう

メニューの **Claude Code 向けの指示をコピー** を押し、`CLAUDE.md`（例: `~/.claude/CLAUDE.md`）に貼ります。
すると Claude Code は、こちらがやることを見つけたときに次のように足します。

```sh
todobar add --from claude "昼のあとで staging の反映を確かめる"
```

## コマンド

| コマンド | すること |
| --- | --- |
| `todobar add [--top] [--from 名前] 文...` | 足す（`--top` で次にやるものに） |
| `todobar list [--all] [--json]` | 残りを出す（`--all` で終えたものも） |
| `todobar done 番号...` / `undo 番号...` | 完了 / 戻す |
| `todobar edit 番号 文...` | 書き直す |
| `todobar top 番号` | 一番上へ |
| `todobar rm 番号...` | 消す |
| `todobar clear` | 終えたものをまとめて消す |
| `todobar show` | メニューバーの文を出す |
| `todobar path` | 保存先を出す |

一覧は JSON のファイル 1 つ（`~/Library/Application Support/todobar/todos.json`、`TODOBAR_DIR` で変えられます）です。
書き換えるたびにファイルに鍵をかけるので、複数の Claude Code のセッションから同時に足せます。
ネットワークには何も送りません。

## ライセンス

MIT
