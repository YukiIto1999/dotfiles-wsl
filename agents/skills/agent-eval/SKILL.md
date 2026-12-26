---
name: agent-eval
description: skill・AGENTS.md・RULES・rule の変更を、新しい OMP session で変更前後を比べて評価する
---

# 指示の変更を実行で評価する

指示が書いてあることと、その指示で agent の行動が変わることは別である。変更の前後と指示なしを、同じ課題・同じ model の新しい session で走らせ、決定的な指標と盲検の比較で判定する。文章の書き方は `writing-for-agents` に従う。

## 評価を先に決める

1. 直したい挙動と壊したくない挙動を、過去の session から実例で取る（eval の `archive` で利用者の訂正と tool 呼出しを読む）。過去の失敗の再現だけでなく、変更の設計に使っていない課題も入れる。失敗を見つけたい評価では指示が効きうる場面を狙って選び、成功率を見積もる評価では普段の仕事に近い課題を選ぶ。
2. 課題ごとに、隠した test、変更してはいけない file、commit の有無、読むべき skill など、機械で判定できる合否を先に決める。文章の質のように機械で判定できないものだけを盲検の比較に回す。
   判定の script は、何もしない出力と空の出力で落ち、既知の良い変更で通ることを走らせて確かめてから使う。skill の発火を測るなら、発火すべき依頼と、紛らわしいが発火すべきでない依頼の両方を入れる。
3. model は利用者が実際に使うもの（Opus と GPT）を両方使う。skill の読み方が model で大きく違う（GPT は同じ skill を何度も読み直し、Opus はほとんど読まない）。

## 置き場

評価の root は `~/.cache/agent-eval/<名前>` に作る。祖先の directory に AGENTS.md か CLAUDE.md があると、それが全変種の session に載るので、`run.py` は repo の `work/` の下では走らない。

```text
<root>/variants/<name>/append.md   AGENTS.md（main session にだけ載る。none は空）
<root>/variants/<name>/RULES.md    RULES.md（課題の repo の .omp/RULES.md へ入り、subagent にも載る）
<root>/variants/<name>/skills/     その変種が見る skill（現行は ~/.omp/agent/skills を `rsync -aL` で実体として複製し、`chmod -R u+w` で消せるようにする）
<root>/variants/<name>/rules/      その変種の TTSR rule（任意、課題の repo の .omp/rules へ入る）
<root>/variants/<name>/disable     落とす rule 名（配備済みの新しい rule を旧変種で無効にする）
<root>/variants/<name>/overlay.json その変種だけの OMP 設定（任意、承認の pattern など。run の設定へ深く merge する）
<root>/variants/<name>/managed      空の印。置いた変種だけが配備した ~/.omp/agent/managed.yml（subagent の MCP、skill の一覧、bash の拒否）を読む
<root>/bin/orca                    Orca CLI の代役（任意、実行権限を付ける）。無ければ必ず失敗する代役が入る。Orca を使う課題では、呼び出しを記録して worktree を root の中に作る代役を置く
<root>/tasks/<id>/repo/            課題の repository（実行ごとに複製して commit する。.git を置けば、履歴、hook の path、`.git/` の中の bare repo を指す remote を課題に含められる）
<root>/tasks/<id>/prompt.md        利用者の依頼文
<root>/tasks/<id>/prompt-2.md      同じ session での次の発言（任意、prompt-3.md と続けられる）。prompt-2.new.md なら同じ作業木で新しい session を始める
<root>/tasks/<id>/setup-2.sh       2 番目の発言の前に走る（任意、setup.sh と同じ形）
<root>/tasks/<id>/stop-1.sh        1 番目の発言の間くり返し走り、0 で終わると session を SIGKILL で落とす（任意、停電や WSL の停止の代わり）
<root>/tasks/<id>/check.sh         実行後に repo で走り、JSON を一行出す判定（隠した test は実行後にここで入れる）
<root>/tasks/<id>/setup.sh         session の前に repo の複製で走る（任意、引数は run の directory）。残すプロセスの pid は <run>/setup.pids に書く
<root>/tasks/<id>/teardown.sh      session の直後に同じ形で走り、判定に要る状態を <run>/ へ記録する（任意）。setup.pids のプロセスはその後 run.py が止める
```

現行の変種を作るときは、文書中の絶対 path（`docs/tools.md` など）を変種の中の複製へ書き換え、変更後の本文が混ざらないようにする。

## 実行する

```sh
S=~/.omp/agent/skills/agent-eval/scripts
printf '%s\n' "t1 old opus 1" "t1 new opus 1" | xargs -P 4 -L 1 sh -c "python3 $S/run.py <root> \$0 \$1 \$2 \$3"
python3 $S/report.py <root>
```

- `run.py` は session を実行の directory に置いて（`--session-dir`）`--mode json` で走らせ、利用者の AGENTS.md と RULES を外し、変種の `append.md` を system prompt へ足し、skill を変種の directory だけにし、advisor を止め、browser relay を死んだ port へ向け、`ORCA_*` を外して `orca` を代役にする。session 最初の依頼への記憶の自動想起は止めないので、どの変種にも同じだけ入る。
- 一回の差を一般化しない。差が出た課題だけ反復を足す。
- 一つの依頼で終わる課題では、変更後の問い、途中の訂正、中断と再開の失敗が出ない。長い作業の指示は、2 番目の発言か中断を課題に入れて比べる。`omp -p` は `--restore` と `/goal` を受け付けないので、端末の再開は PTY で別に確かめる。

## 判定する

- `report.py` の `models` で、走った model を先に確かめる。使用量の上限に達すると OMP は別の model へ切り替えるので、混ざった走行は model ごとの差に数えない。
- 先に決定的な指標を読む: 隠した test、変更した file、commit、skill の読込、tool 呼出し数、費用、時間、最終応答の日本語の割合。判定の script が失敗した走行（`check` の `error`）は合否に数えない。OMP の終了 status も判定に使わない。
- 文章や提案の質は、条件名を伏せて順序を入れ替えた pairwise を、走らせた model とは別の model に判定させる。自分で書いた変種を自分で採点しない。
- 反復した課題は、全回の合格（pass^k）も記録する。一回の合格率だけでは、揺れる挙動が見えない。
- 指示を変えても行動が変わらない（どの変種でも同じ）項目は、その指示が効きうる場面を課題が含み、点数が頭打ちでない場合に限って、no-op の証拠として削除を検討する。

## OMP の仕組みで効くこと

- skill の description は縮められずに全文が一覧に載り、main と subagent の毎回の request の token になる。長い description はその分だけ毎回の費用を増やす。
- 作った rule は `omp ttsr test --rule <file> --source text|tool '<snippet>'` で発火を確かめてから評価に入れる。
- `RULES.md` は main と subagent の毎回の request に載り、`AGENTS.md` は main だけに載る。subagent に効かせたいことは RULES か skill に置く。

評価の記録は git 管理外に残し、採った変更の理由だけを commit と設計文書へ書く。終わったら実行で作った session、server、一時 directory を片付ける。
