# todobar

[English](README.md)

キーボードだけで使える Mac の ToDo です。自分でも、Claude Code からも足せます。

どこからでも **Command と Shift だけを押して離す**（または **⌃⇧T**）と、Raycast のように画面の真ん中に窓が出ます。操作はすべてキーボードで、Esc でしまいます。

- `n` で今いる列に新しいカードを書けます（進行中なら始めた状態で）。最後に `@明日 9時` と書くと期限になります（`12/20 15:00`・`金曜`・`+3d` なども可）。
- Linear のようなボード（やること・進行中・終えたもの・Linear）。`h` `j` `k` `l` でカードを移動、`Space` でつかんで `h` `j` `k` `l` で運ぶ、`f` で探す、`Enter` でカードを開く、`x` で完了、`d` で期限、`t` で一番上へ、`⌫⌫` で消す。
- `⌘K`（または `:`）でコマンドの一覧。Linear・設定・終了などはここから。
- 期限切れには印が付き、期限が来ると通知します（時刻のない期限は当日 9:00）。
- 自分の担当の Linear の課題も出せます（任意・読むだけ）。
- 白黒とアクセントの色 1 つ。明るい画面・暗い画面の両方に対応。

Command と Shift だけで開くには、Mac の「アクセシビリティ」の許可が要ります（初めて起動したときに聞きます）。⌃⇧T は許可なしで使えます。メニューバーの件数の表示は任意です（⌘K →「メニューバーにも出す」）。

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

コマンドの一覧（⌘K）の **Claude Code 向けの指示をコピー** を選び、`CLAUDE.md`（例: `~/.claude/CLAUDE.md`）に貼ります。
すると Claude Code は、こちらがやることを見つけたときに次のように足します。

```sh
todobar add --from claude "昼のあとで staging の反映を確かめる"
```

## キーボード

Command と Shift だけを押して離すか、**⌃⇧T** で開きます。開くと一覧にいます。

| キー | すること |
| --- | --- |
| `j` / `k`（↓ / ↑） | 下 / 上へ |
| `⌘K` か `:` | コマンドの一覧（j / k、Enter か番号で実行、Esc で戻る） |
| `f`（または `/`） | 探す。書くと絞り込み、Enter で一つ目のカードを選んでボードへ。ボードで Esc を押すと絞り込みを解く |
| `h` / `l`（← / →） | 左 / 右の列へ（自分で決めた列・Linear） |
| `Space` | 選んだカードをつかむ（浮き上がる）。つかんだまま `h` / `l` で左 / 右の列へ（続けて押すと端まで）、`j` / `k` で列の中の下 / 上へ。Space を押したまま動かして離すと置く。1 回押してつかみ、もう一度押して置くこともできる |
| `g` / `G` | 列の先頭 / 最後へ |
| Enter | カードを開く（題・説明・状態・期限・緊急度。Linear は開く） |
| `e` | 題を書き直す |
| `p` | 緊急度（`h` / `l` で 緊急・高・中・低・なし を選んで Enter、または `1`〜`4`、`0` でなし） |
| `x` | 完了（終えたものは戻す） |
| `d` | 期限を決める。`h` / `l` で 今日・明日・+3d・+1w・なし を選んで Enter、または日付を書く（12/20 15:00、金曜）。Esc でやめる |
| `w` | ワークスペース（別のボード）を切り替える。上の段の左の名前を押しても開く |
| `⇧Space` | 新しいワークスペースを作る |
| `s` | 並び替え（自分で並べた順・期限が近い順・緊急度が高い順・新しい順・古い順・題の順。覚えておく） |
| `t` | 一番上へ |
| `⌫` を 2 回 | 消す |
| `n` | 今の列に新しく作る（Enter で作る、Esc でやめる） |
| `⌘,` | ステータス（列）の設定。上の段の「ステータス」からも開ける。マウスでも、キー（`n` 足す・Enter 名前・`t` 種類・`J` `K` 並べ替え・`⌫⌫` 消す）でも |
| `r` | 更新 |
| Tab | 上の欄 ↔ 一覧 |
| Esc | 欄から抜ける・開いたカードから戻る。ボードにいるときは閉じる |

開いたカードでは `e` 題、`i` 説明（何行でも。Esc で保存して戻る）、`d` 期限、`p` 緊急度、`H` `L` 列を移す、`x` 完了。

## Linear

コマンドの一覧（⌘K）の **Linear の設定** を選んで、個人の API キー（Linear → Settings → Security & access → Personal API keys）を貼ります。
キーは Mac のキーチェーンに保管し、`api.linear.app` にだけ送ります。自分の担当の開いた課題（進行中が先、そのあと優先度の順）を出し、押すと Linear で開きます。Linear を書き換えることはありません。**今のサイクルだけ** をオンにすると絞れます。

## コマンド

| コマンド | すること |
| --- | --- |
| `todobar add [--top] [--due 期限] [--from 名前] 文...` | 足す（`--top` で次にやるものに） |
| `todobar due 番号 期限` | 期限を決める（`none` で外す） |
| `todobar priority 番号 urgent\|high\|medium\|low\|none` | 緊急度 |
| `todobar note 番号 文...` | 説明（文が無ければ消す） |
| `todobar move 番号 列` | 列を移す（列の id か名前） |
| `todobar space` | ワークスペースの一覧。`add 名前`・`rename 名前 新しい名前`・`rm 名前 [--force]`。ほかのコマンドの前に `--space 名前` を付けると、そのワークスペースで動く |
| `todobar status` | 列の一覧。`add 名前 [--kind todo\|started\|done]`・`rename`・`rm`・`left`・`right`・`kind` |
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
