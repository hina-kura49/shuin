# todobar

[English](README.md)

Mac のメニューバーに出る ToDo です。自分でも、Claude Code からも足せます。

メニューバーには、残りの件数が出ます（例: `☐ 3`）。メニューの **メニューバーに次の 1 件も出す** をオンにすると `☐ 3 · PR を見る` のように出ます。
押すと一覧の窓が開きます。

- ToDo を足せます。期限も付けられます（`12/20 15:00`、`明日 15時`、`金曜`、`+3d` など）。
- ○ を押すと完了。行に重ねると、一番上へ・期限を決める・消すのボタンが出ます。
- 期限切れは赤、今日が期限のものはオレンジ。期限が来ると通知します（時刻のない期限は当日 9:00）。
- 自分の担当の Linear の課題も見られます（任意・読むだけ）。
- メニューバーに出すものは ⚙ で選べます: 期限切れの数（`!1`、既定でオン）、今日が期限の数（`⏰2`）、次の 1 件、Linear の課題の数（`L 4`）。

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

## キーボード

どこからでも **⌃⇧T** で開きます。開くと一覧にいます。

| キー | すること |
| --- | --- |
| `j` / `k`（↓ / ↑） | 下 / 上へ |
| `h` / `l`（← / →） | 前 / 次の区切りへ（ToDo・終えたもの・Linear） |
| `g` / `G` | 先頭 / 最後へ |
| `x`・Enter・Space | 完了（終えたものは戻す、Linear は開く） |
| `d` | 期限を決める（書いて Enter、Esc でやめる） |
| `e` | 書き直す |
| `t` | 一番上へ |
| `⌫` を 2 回 | 消す |
| `a` | 足す |
| `v` | 終えたものを出す / しまう |
| `r` | 更新 |
| Tab / Shift-Tab | 足す欄 → 期限の欄 → 一覧 |
| Esc | 欄から抜ける。一覧にいるときは閉じる |

## Linear

⚙ の **Linear をつなぐ…** を押して、個人の API キー（Linear → Settings → Security & access → Personal API keys）を貼ります。
キーは Mac のキーチェーンに保管し、`api.linear.app` にだけ送ります。自分の担当の開いた課題（進行中が先、そのあと優先度の順）を出し、押すと Linear で開きます。Linear を書き換えることはありません。**今のサイクルだけ** をオンにすると絞れます。

## コマンド

| コマンド | すること |
| --- | --- |
| `todobar add [--top] [--due 期限] [--from 名前] 文...` | 足す（`--top` で次にやるものに） |
| `todobar due 番号 期限` | 期限を決める（`none` で外す） |
| `todobar list [--all] [--json]` | 残りを出す（`--all` で終えたものも） |
| `todobar done 番号...` / `undo 番号...` | 完了 / 戻す |
| `todobar edit 番号 文...` | 書き直す |
| `todobar top 番号` | 一番上へ |
| `todobar rm 番号...` | 消す |
| `todobar clear` | 終えたものをまとめて消す |
| `todobar show` | メニューバーの文を出す |
| `todobar json` | すべてを JSON で出す（期限の状態 `overdue`・`today`・`soon`・`later` つき） |
| `todobar remind` | 知らせる時刻が来たものを出し、知らせ済みにする |
| `todobar path` | 保存先を出す |

一覧は JSON のファイル 1 つ（`~/Library/Application Support/todobar/todos.json`、`TODOBAR_DIR` で変えられます）です。
書き換えるたびにファイルに鍵をかけるので、複数の Claude Code のセッションから同時に足せます。
ネットワークには何も送りません。

## ライセンス

MIT
