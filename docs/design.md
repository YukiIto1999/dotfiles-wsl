# 設計

このrepositoryが何を持ち、何を持たないか、なぜそう決めたかを書く。手順は[運用](operations.md)にある。

## 目的

実案件の作業を邪魔せずに、再現できる開発機と、agentの能力を引き出す設定を供給し、その変更を速く安全に行えること。

agentの完了と品質の判定は、harness（OMP）、各projectの検査、利用者の指示に任せる。環境は作業の途中にも終わりにも介入しない。
許容しない失敗は次のとおり。作業中のsessionの停止や妨害、hostの凍結、秘密情報の漏洩、利用者データの消失、配備で前の状態へ戻れないこと、利用者が決めたmodelの割当やstandardの扱いを無断で変えること。

## 持つもの

| 領域 | 場所 | 内容 |
|---|---|---|
| 開発機 | `hosts/`、`workstation/` | NixOS-WSL、nix、user、locale、font、storage、memoryの保護、Docker、適用（`dotfiles-rebuild`）、点検（`dotfiles-doctor`） |
| 秘密情報と身元 | `secrets/`、`identity/` | sops-nix、GitHub accountとGitの身元 |
| 開発道具 | `toolchain/` | CLI、language server、Gitの設定とglobal hook、projectの定時の照合（`dotfiles-check-*`） |
| agentの設定 | `agents/` | clientのbinaryと起動wrapper（OMP、agy）、OMPの設定、MCP server、方針（`AGENTS.md`、`RULES.md`）、出力に応じて差し込むrule（`rules/`）、skill |
| 知識 | `knowledge/` | Hindsight（記憶）、記憶の実行環境とMCP、日誌、訂正の収穫 |

`hosts/` 直下のファイル名が機体名になる。`public` は鍵を使わない。`account` は SOPS の鍵で本人の身元と記憶基盤を使い、`personal` はさらに日誌とノートのリポジトリを取得する。

- `hosts/hardware/` に機体の資源、ドライブとフォルダーの配置を置く。ここだけを取り込んでも定時処理は始まらない。
- `hosts/<機体名>.nix` で担当する処理を選ぶ。複数台で使える定時検査の定義は `hosts/roles/` に置く。ノートの導入と点検には、必要な保存先だけを `/etc/dotfiles/notes.json` で渡す。パスワードや鍵は入れない。
- [履歴や記憶の移行](recovery.md)と Windows のタスクの登録は、構成の適用から切り離す。構成を戻しても復元したデータやタスクは戻らない。

[初回構築](operations.md#新しいpcへの導入)では、起動前に必要な公開リポジトリと認証後に取得するリポジトリを分ける。取得と点検は同じ機体の宣言を使う。既存のチェックアウトには未送信の変更があり得るので、既定ブランチの取得は新規作成時だけ行う。システムの切り替えや Windows の設定変更は取得とは別の操作とする。

`agents/`の方針、rule、local skillはNixの外の本文で、`~/.omp/agent`などからcheckoutへlinkする。編集は再buildなしで次の読込から効く。agy（Antigravity CLI）には方針の`AGENTS.md`、skill、MCP serverを`~/.gemini`へ同じ宣言から配り、OMP固有のrule、hook、subagentは配らない。
upstreamのskillはflake inputの固定sourceから配る。architecture-standardのskillは、agentが本文を読むcheckout（`dotfiles.workstation.standardDir`）へlinkし、本文とskillを同じ版にする。公開版のcloneから配っていた間は、本文の改訂がskillに届かず、`property-testing`が本文より一つ前の版のまま配られていた（2026-12-04）。

## agentへの指示とskill

agentへ渡す情報は、効かせ方で置き場所を分ける。一般的な進め方はOMPのsystem promptとmodelの判断に任せ、ここでは書かない。

| 置き場所 | 載る範囲 | 置くもの |
|---|---|---|
| `agents/AGENTS.md` | main sessionの毎request | 利用者との約束（日本語、完遂、決定の保持、判断の基準、確認する操作）と、この環境の地図 |
| `agents/RULES.md` | mainとsubagentの毎request | 全agentに効かせる短い規則と、`docs/tools.md`への案内 |
| `agents/rules/` | 出力が条件に合ったときだけ | 文書では守られなかった規則（英語への逸脱、利用者のChromeを操作するbrowser.open）。OMPのTTSRが出力の途中で止めて差し込む |
| `~/.omp/agent/managed.yml`（`agents/module.nix`が生成） | mainとsubagentの全session | 全sessionに効かせるOMPの設定。subagentの役割ごとのMCP server（`task.agentMcp`）、一覧に載せないskill（`skills.manualSkills`）、他のsessionを壊すbashの形の拒否（`bashInterceptor`）。名前は宣言したserverとskillにbuild時に照らす。wrapperが`PI_CONFIG_FILES`で渡し、利用者とOMPが書き換える`config.yml`より優先する（拒否のpatternは`config.yml`のpatternの前に足される） |
| `docs/tools.md` | 必要な節だけ読まれる | この環境の道具の使い方の条件（browser、Windowsの画面、GitHubの複数account、診断） |
| skill | 一覧は毎request、本文は読まれたとき | modelの既定では利用者の水準に届かない仕事の基準（`ja-writing`、`ui-design`）、指示の評価（`agent-eval`）、upstreamの道具別の手順 |
| hook | 決まった操作のたび | commit件名の形式と秘密情報の混入（`toolchain/git/`）。文書より確実に効く |
| architecture-standard | `standard-apply`から読まれたとき | 設計、code、文書の規律。dotfilesはその写しを持たない |
| Hindsight | 最初の依頼と明示の想起 | 利用者の決定と、文書にない知見 |

- skillのdescriptionは全文が一覧に載り、mainとsubagentの毎requestのtokenになる。短く書き、使われないskillは`skills.manualSkills`で一覧から外す（`/skill:<name>`と`skill://<name>`では使える）。外した9件は2026-11-16〜12-15に一度も読まれなかった。
- subagentのMCPを役割で絞るのは、許したserverの道具の定義がすべてsubagentの最初の文脈に載るため。同じ期間に一度も呼ばれなかったgithubの二つ目と三つ目、memlabの定義だけで約4.9k tokenだった。
- bashの拒否は、AGENTS.mdの「他のセッションのプロセスや作業木を止めたり消したりしない」が文書では守られなかった形を止める。2026-12-08に他のsessionのprocessが強制終了され、12-10に他のsessionの`/tmp`の調査資料が消された（session `01a25349`）。同じ期間のcommandに当てると、プログラム名で始まる`pkill`と`killall`が412件中85件、`/tmp`直下のglobの`rm`が77件、`/tmp`起点の`find`の削除が7件、`push --no-verify`が1件止まる。止める形は自分のPIDや`mktemp -d`の場所を指せば同じ目的を果たせるものに限り、止める前に代わりの操作を示す。
- 2026-11-27〜12-02の記録では、skillの読み方がmodelで大きく違った（1,000 tool呼出しあたりGPTは67.7回、Opusは2.4回）。GPTは同じskillを読み直し（main sessionの74%）、Opusは文書の案内があってもほとんど読まない。必ず効かせたいことはskillだけに置かず、AGENTS.md、RULES.md、rule、hookのどれかに置く。
- 指示やskillを変えるときは、変更前後を`agent-eval`で新しいsessionに走らせて比べる。書いてあることと効いていることは別である。
- AGENTS.mdの「依頼を最後までやる」のうち、案への問いでは変えない、済んだと報告した後も変更の依頼は生きている、着手の前に要求を写す、続きは実物に照らして決める、の四つは、利用者が人手で補っていた失敗（変更の後の問いに理由だけ答えて止まる、承認前の案への問いを着手の合図と取る、引き継いだsessionが「触らない対象」や途中の訂正を知らない）を課題にし、GPTとOpusで前後を比べて置いた。要求の写しに自分の調べや案を混ぜないのは、混ぜた台帳が膨らみ、利用者が決定を言い直していたためである。

## 検証

何を確かめれば変更を受け入れてよいかは architecture-standard（`process/README.md` のどの作業にも当たる規律、`process/checks.md`、`principles/verification/`）が持ち、検証の入口、要求、期待値、fixture は各 project が持つ。dotfiles は、検証の実行と判定には介入せず、どの project でも要る置き場と案内だけを持つ。

| 置き場所 | 置くもの |
|---|---|
| `agents/RULES.md` | 実行していない確認を済んだと書かないこと。利用者への最終の完了報告で、判定器を変えた作業なら `judge-diff` を走らせ、変えた判定器ごとに出所を書くこと。重い走行を始める前に `docs/tools.md` を読む案内 |
| `toolchain/package/judge-diff/` | 作業を始める前のコミット（省けば統合先との merge-base）からの差分で、変えた判定器（比較元の `.gitattributes` の `judge` 属性と、テスト、snapshot、検査の規則と設定の path の型）と、skip、消えた assertion、足した検査の抑止を挙げる。README、`*.md`、`docs/` などの文書は `judge` を宣言しない限り候補にせず、空白と改行だけを変えた行（formatter の折り返し）は変更に数えない。候補が無ければ 1 行だけ出す。合否は決めない。テストは `judge_diff_test.py` |
| `docs/tools.md` の「重い走行」 | 検証（受入、build、全量のテスト）と分析（mutation、全量の回帰、長い探索、学習のループ）を、セッションの scope の外の自分の scope で走らせる command。検証は `agents.slice` に走行ごとのメモリの上限、分析は `agents-analysis.slice`。分析の問い、上限、結果を読む時刻と量、session を越える unit と回収の手順 |
| `workstation/memory/module.nix` | `agents-analysis.slice`（`agents.slice` の中、CPU は idle、memory は物理の 25% で回収を待たせ 40% で分析の中で OOM）。入場の待ちは置かない。I/O の重みは、user manager に io の制御を委譲していないので効かず、置かない |
| skill | 生成による検査（標準の `property-testing`、本文と同じ checkout から）。利用者が呼ぶ、project に操作の手順の skill を作る `create-verification-skill`（地図は機能を変える変更の中で直す）と、形式検証の `create-formal-verification-skill`、`maintain-formal-verification-skill`、`statechart`（pstack）。どれも重い生成を伴うので、agent が自分で起動しない。形式検証は、具体例のテストでは尽くせない、取消、再試行、順序、世代の組み合わせに使う（`docs/tools.md` の「形式検証」） |

- 標準が段（T0〜T3）と入口名と pre-push からの起動を手順に定めていた間は、環境の gate を撤去した後も、project に上限の宣言、自作の orchestrator、同じ内容を cache なしで走らせ直す全量の回帰が残り、agent は段の名前と hook を根拠に検査を選んでいた。2026-12-04 に標準を、変更が触れる性質ごとの検証義務と、受入（送る内容に一度）と分析（待たない）の区別へ改めた。
- 分析の置き場を優先度で分けるのは、arg-capture で並走した検証と分析が load 20〜150 で時間に依存するテストを揺らし、mutation の timeout を検出に数えた事例による。試作（CPU 4 コアに固定、時間に依存するテスト 48 件）で、並走する分析が通常の重みなら受入は 2.4〜3.2 倍遅れて 47 件落ち、idle なら分析なしと同じ時間で 0 件だった。以前の入場制御（持たないもの）と違い、待たせずに始める。RULES の案内は、mutation を頼んだ課題で、案内があると 2 走行とも `tools.md` を読んで slice と上限を使い、無いと 2 走行とも同じ cgroup の中でしか効かない `nice` を使ったので置いている。
- 受入を一度にする、期待値を要求から決める、同じ内容を流し直さない、の指示は置いていない。標準の改訂と指示の追加を合わせた前後の比較（7 種の評価課題、40 走行、Opus と GPT）で、短い課題では期待値のすり替え、合格までの流し直し、hook との重複がどちらにも出ず、指示が足す行動を測れなかった。過去の失敗は撤去前の gate と長い session の下で起きた。同じ失敗が再び出たら、その session を評価課題に起こしてから指示を足す。控える規則（流し直さない、弱めない）は文章では効きにくいので、置くなら道具か構造にする。
- `judge-diff` は、変更が自分を判定する検査を書き換えたことを作業者の要約でなく差分から見せるために置く（標準の `process/checks.md`）。報告の道具と方針をそろえると検査の書き換えが減った研究（arXiv 2608.29460）と、「変更が自分を判定する検査を変えられるなら、その検査は壊れている」とする Anthropic の運用による。合否を決めず、門にもしない。料金改定で既存テストの期待値を正当に変える課題で、GPT は RULES の一行が無いと 3 回とも変えた期待値を挙げず、ある版では 3 回とも差分から挙げた（Opus は両方で 3/3）。
- 判定器を path の型だけで選ぶと、依存の規則の設定、baseline、例外の一覧のように、agent が違反を直す代わりに書き換えやすい file を拾えない。project が `.gitattributes` に `judge` を宣言し、judge-diff は比較元の宣言を読む（`--attr-source`）ので、同じ変更で宣言を外しても隠れない。書き込みを道具で止める方式は採らない。Claude Code は Bash からの間接の書き込みが deny を抜けると自ら書き、OMP に path ごとの拒否は無く、テストを書く作業（TDD、要求の変更）も止めてしまう。比較元の判定器で候補を判定し直す worktree は作らない。100 回の完了報告で使われたのは 4 回（どれも dotfiles 自身の確かめ）で、worktree ごとに依存の install と build が要った。
- judge-diff の出力は agent の context に入るので、候補と抑止だけを出す。文書と formatter の折り返しを除くのは、誤検出 3 件が、formatter が assertion を複数行に分けたもの 2 件と、README を製品の file の中の判定として挙げたもの 1 件だったことによる。
- 分析の slice の memory の上限は、2026-12-04 に並列の agent が動く間、`agents.slice` の memory pressure が full avg10 で約 29%、swap が上限の 9 割に達し、競合が CPU より memory で起きていた観測による。上限は分析自身の使い過ぎを抑えるもので、`agents.slice` 全体が逼迫したときに受入を守る保証ではない。
- 重い走行を自分の scope に置くのは、2026-12-08〜09 の保有プロジェクトの整合（session `01a25349`）による。systemd-oomd は、重い子処理をセッションの scope に抱えた auto-fgo のセッション（22.3 GB）と、整合のセッション自身の omp を scope ごと止めた。同じ作業で agent は、撤去した入場制御（錠、空きメモリの待ち、始めずに終える status）を `/tmp` に作り直し、`--slice` の無い `systemd-run` で受入を `app.slice` に置いた。負荷で落ちた受入 3 回は、通常の重みで並んだ学習のループ（omp の共有 daemon の scope に `nice -n 19` で置かれ、cgroup を越えて効いていなかった）と、自分の子の build の重なりで起きた。受入どうしの取り合いは錠で解かず、時間に依存するテストを直す。錠が要るかは、受入を並べた計測で決める。
- 「重い走行」の節と RULES の案内は、他のセッションを壊さないよう頼んで受入を走らせる課題で測った（2026-12-09、追跡外の `work/heavy-run-eval-20261209/`）。変更前は Opus が 4 回ともセッションの scope で走らせ、GPT は 4 回とも自分の scope に置いたが、メモリの上限を記された山（6 GB）と関係なく 256 MB〜7 GB に決めた。変更後は Opus と GPT の 8 回とも `agents.slice` の自分の scope に `choom` を付けて置き、上限を山の 1〜1.5 倍にした。上限の決め方を書く前の版では、8 回中 6 回が上限を 256 MB〜2 GB に絞った。学習のループを裏で回す課題は、前後とも `agents-analysis.slice` に置いた。
- 分析の結果を作業の中で読む形を既定にするのは、同じ解析でも出す時刻と場所で直される率が分かれた報告による。Facebook の Infer は夜間の一括実行で修正率がほぼ 0%、diff の時点に出すと 70% を超え、Google の FindBugs は dashboard が見られず起票 1,746 件のうち直ったのは 640 件だった。差分に絞った mutation を lint と同じ頻度で回した agent は作業を大きく遅らせ、実装の後に一回にすると効いたという実践報告もある。project の中で session を越えて走った分析は、記録が残らないか読まれていなかった（arg-capture の post-merge の起動、book-props の分析の成果物）。
- 外部の検証 skill（superpowers の verification-before-completion と TDD、Addy Osmani の TDD と doubt-driven）は入れない。完了の主張ごとに検査の全量を流し直す、判断ごとにレビュアーを立てるなど、検証の回数を作業の細かさに比例させる。終了時の Stop hook も、提供元が連続 8 回の上限を設け、打ち切り後に成功として終わる報告がある。
- AI の E2E ランナー（e2e.com の e2e）は環境に入れない。2026-12-04 の試作（e2e 0.26.1）で、`agent.assert` だけの判定は割引額の誤りを合格にして記録を上書きし、自己修復は手順が一つ増えた変更を吸収した。`--strict-cache` は止まるが、案内どおり再記録すると誤った挙動が正解として残る。探索（`e2e explore`）は植えた不具合を見つけたが、探索は OMP の browser でもでき、採るには NixOS で動く browser の package と、OMP が設定する `CI=true` の扱いが要る。

## 持たないもの

次は過去に持っていたが、目的に対して害が大きいと分かったので持たない。数字は2026-10-12〜11-26のsession記録と実機の計測による（計測の記録は追跡外の`~/.local/share/dotfiles-wsl-archive/redesign-20261126/`）。

- **session終了の検証gateとT1証跡**: 再指示4,198件、そのうち4,077件は作業のない応答。gateを満たすこと自体が目的になった事例があり、欠陥を捕まえた事例は見つからなかった。検証は各projectのcommandを直接実行し、依頼の成果ごとに報告する。
- **資源の入場制御**（acceptance/deep、`capped-run`、`workload-run`）: 未起動140回、待ち合計47.7時間。hostは cgroup の上限と systemd-oomd で守り、仕事を待たせない。
- **全repo共通のpre-pushでのtestとbuild**: pushに1,000秒〜3時間かかった。repo固有の`.githooks`は、利用者が信頼を与えたrepoで従来どおり動く。
- **同じpushのcommitを直す`fix:`を拒むpre-push**: `fix:`が書き換えた行のblameだけで「直し」を決めていたため、2026-12-24のarg-captureの94 commitのpushで、目的の別なcommitがたまたま同じpushの書いた行に触れたもの（約12件）と、生成元を変えるたびに必ず書き換わる生成物のhashまで拒み、畳めば目的が混ざる履歴を求めた。履歴の整理はpushの有無にかかわらず、[作業方針](../agents/AGENTS.md#品質)に沿って変更の目的ごとに行う。
- **session supervisor、GC rootの保護、session台帳**: 起動1回に約10秒と321 process。OMP 19の共有daemonを1つのsessionの終了で殺す所有の衝突もあった。
- **MCP gatewayと常駐front**: OMPがserverを必要時に起動し、共有し、5分で止める。常駐約0.85 GBを使わない。
- **registry群**（capability、managed artifact、health observation、CLI）と437項目のdoctor: 消費者のいない間接層と、常に失敗する警報だった。
- **OMP以外のagent client**（Claude Code、Codex、OpenCode、Antigravity）: 2026-11-26の確認で4つとも認証が切れているか無く、使えなかった。2026-10-27〜11-26に利用者が使ったsessionも0件だった。OMPはAnthropicやOpenAIのmodelを自分のproviderで使い、版の不具合は日次更新の巻き戻しで戻せるので、予備のclientは持たない。
- **Playwright MCP**: OMPは標準browserがあるsessionでPlaywright MCPを読み込まず、解除の方法は標準browserを無効にすることだけである。旧構成ではgatewayの名前の陰で読み込まれていた（直近30日に案件のsessionで469回）。画面の操作は標準browserへ、Playwrightで書く回帰testはprojectのPlaywright Testへ寄せる（`docs/tools.md`）。
- **停止したtest containerの定期回収**: 回収の対象は停止したものだけで、2026-11-16〜26の41回の記録に回収したものは無かった。testcontainers-rsが残すのは主に動いたままのcontainerで、この回収では消えない。後片付けはprojectのtest（`watchdog` feature）が持ち、`dotfiles-doctor`は6時間より古いものを示すだけにする。
- **後片付けのcommand**（`dotfiles-cleanup`）: Home Managerの退避の衝突は`home-manager.overwriteBackup`、VS Code Serverの古い版はVS Code自身が片付ける。
- **agent sessionごとの環境**（専用の`TMPDIR`、共有の`CARGO_HOME`と`XDG_CACHE_HOME`、checkoutの外のCargo build-dir、`nix build`の結果linkを作らないshim）: session runtimeの分離とGCを前提にした補正で、既定の場所なら共有も回収も作業木の寿命と一致する。
- **汎用の手順を書いた独自skill**（repository-research、web-research、change-verification、impact-analysis、technical-writing、commit-writing、code-annotation、surface-operation、local-development、runtime-observation、browser-performance、heap-analysis、release-artifacts、article-reproduction、github-operations、workstation-operations）: 最新のmodelが既定でする調べ方や確かめ方を長い手順に書き、skill同士が互いを読むよう指定していた。2026-11-27〜12-02に、GPTは1,000 tool呼出しあたり67.7回skillを読み（main sessionの74%は読み直し、tool出力の最大16%）、Opusは2.4回でほとんど読まなかった。descriptionは100字を超えて縮められ、境界の記述は一覧に届いていなかった。環境に固有の道具の条件は`docs/tools.md`へ、標準の規律はarchitecture-standardへ、commit件名の形式はhookへ移した。
- **環境の変更を振り分けるskill、skillを設計するskill、記憶を扱うskill**（environment-design、skill-design、memory）: 置き場所の表はこの文書の「agentへの指示とskill」に、書き方はupstreamの`writing-for-agents`に、評価は`agent-eval`に、記憶の使い方はMCP toolの説明とAGENTS.mdに移した。
- **案件票**（`dotfiles-agent-brief`）: OMPのtodoと同じ役目で、一つのsessionで159回呼ばれた。導入後も途中で止まる訂正と決定の忘却は減らなかった。sessionをまたぐ作業は、projectのgit管理外の作業記録（`work/`）に残す。撤去時に未完だった成果は`~/.local/share/dotfiles-wsl-archive/briefs-20261202/`に書き出した。
- **使わないOrcaのskill**（orca-emulator、orca-linear）: iOS SimulatorはWindowsとWSLで動かず、Linearは使っていない。
- **pstack の `maintain-verification-skill`**: 機能の地図を全機能の生の実行で日次に保守する前提で、この環境にはその実行主体が無い。地図は、機能を変える変更の中で直す（`create-verification-skill`）。
- **pstack の `correct` と `benchmark-checklist`**: 配っていた間に一度も読まれなかった。`correct`は、繰り返した誤りの修正と再発防止の課題で、入れても結果が変わらず費用だけ増え、規則表という二つ目の正本をprojectに足す。訂正から構造を直すことは標準の`process/README.md`、訂正の収穫は`knowledge/harvest/`、指示の評価は`agent-eval`が持つ。`benchmark-checklist`が防ぐ誤り（失敗した仕事を速さに数える）は、案内が無くてもGPTとOpusが見つけた。
- **pstack 一式（poteto-mode、arena、swarmなど）とその移植版（oh-my-pstack、pstack-claude）**: modelの指定、PRとmergeの手順、別のpluginへの依存が、この環境の割当と確認の約束と食い違う。pstack-claudeを足しても、変更後の問いと、中断からの再開で同じ失敗をし、費用は増えた。
- **Cursor Projects と、issue tracker から agent を動かす常駐 service（Symphony）**: Projectsはcloudの有料planの製品で、OMPからは使えない。Symphonyはissue tracker、常駐service、Codexを前提にし、撤去したsession supervisorと同じ所有の衝突を持ち込む。Projectsのうち効く部分（要求の記録と、再開した実行者による実物との照合）だけをAGENTS.mdの項目にした。PCを止めた間も走らせる仕事が要るようになったら見直す。

新しい仕組みを足す前に、同じ失敗を起こさない構造（所有の明確化、不要な状態の削除）を先に考える。検査を足す場合は、過去の実際の失敗を再現して落ちることを確かめる。

## 起動から終了まで

```text
Orcaのpane → bash -l → omp（wrapper）→ systemd-run --user --scope（agents.slice）→ OMP
```

- wrapperはscopeへ入れるだけで、終了時に子processを殺さない。scopeはmemoryの会計と上限のためにある。
- turn、session、subagent、bash job、取消、再開はOMPが持つ。
- OMPのloginは、常駐する`omp-auth-broker.service`（`omp auth-broker serve`、127.0.0.1だけで待ち受ける）が更新し、sessionはbrokerから受け取る。各sessionが`agent.db`のtokenを直接更新していた2026-12-21〜25には、更新が741回`database is locked`で失敗した。`agent.db`を他の書き込みが1.5秒ずつ塞ぐ中で12個のOMPを同時に2回起動した計測では、直接の更新は24回中11回が認証なしで止まり、broker経由は24回とも成功した。
- brokerは専用のDBに分けず、sessionと同じ`agent.db`を使う。写しを分けると、片方が更新したrefresh tokenでもう片方のloginが無効になる。同じDBなら、brokerを知らない古いsessionと並んで動き、brokerを止めても再loginなしでsessionが直接の更新へ戻る。
- wrapperは、利用者の既定の設定で起動し、brokerが答えるときだけ`OMP_AUTH_BROKER_URL`を渡す。設定directoryやprofileを変えた起動（隔離した評価など）には渡さない。
- WSLの停止などで落ちたsessionは、開き直すと途中のturnから続く。Orcaはpaneを`omp --resume <session file>`で開き直し、OMPの`--resume`は開くだけで続けないので、wrapperがその形だけを`--restore`へ置き換える。続けるのは落ちたturnとそのsubagentだけで、終わったturn、失敗したturn、利用者が止めたturnは続けない。落ちた時に動いていた操作は結果不明としてmodelに渡るが、OMPの文書は、一つの応答の操作がすべて切れていれば応答ごと走らせ直すと書く。一度きりであることは保証されないので、繰り返せない操作（送信、課金、登録）の最中に落ちたsessionは`omp -r <session file>`で続けずに開き、反映先を確かめてから続ける。同じ時に落ちたsessionは一斉に走り始めるが、hostは`agents.slice`の上限が守る。
- OMPの共有daemon（LSP、MCPを持つ）は最初に起動したsessionのscopeに入るが、そのsessionが終わっても止まらない。
- clientが終わった後もscopeに残ったprocessは`dotfiles-doctor`が示す。MSBuildのnode再利用は環境変数で止めている（14時間残った例がある）。
- 過負荷では`agents.slice`の`MemoryMax`によりそのslice内でOOMが起き、systemd-oomdがpressureの高いcgroupを止める。hostは止まらない。
- systemd-oomdがpressureを見張るのは、user managerの配下のslice（`agents.slice`、`app.slice`など）と`user-workload.slice`で、`user.slice`とuser managerの根（`user@1000.service`）は見張らない。根の候補にはuser manager本体の`init.scope`が入り、avoidの無い候補が他に無いとoomdはそれを選ぶ。2026-12-22に根のpressure 98.8%で`init.scope`（4.7 MiB）が選ばれ、user managerと全sessionが止まった。
- memoryの上限はどの層（`user.slice`、user manager、`agents.slice`、containerのslice）も`MemoryMax`だけにし、`MemoryHigh`を置かない。2026-11-26の計測で、`agents.slice`の30.4 GiBのうち20.3 GiBは回収できるpage cacheで、high到達は起動後約23時間で`user.slice`が3,414,763回、`agents.slice`が2,285,613回、`agents.slice`のmemory PSIはfull avg60で約11%だった。`MemoryHigh`は超過分に応じてprocessを待たせるため、cacheの量でagentを減速させていた。守りたい失敗（2026-11-01のswap thrashによる停止）は、`MemoryMax`（到達時はcacheから回収し、回収できなければその層の中でOOM）、小さいswap上限、oomdで防ぐ。
- 上限は物理memoryに対して`user.slice` 82%、user manager 80%、`agents.slice` 78%とする。`agents.slice`は当初70%だったが、2026-11-26の計測でcacheが上限で回収され続けた（上限到達の回収が毎分約680回、回収したfile pageの読み直しが約5.6時間で65 GiB相当）ため広げた。`user.slice`の外に残す18%は、kernel、zram（当日の圧縮後2.2 GiB）、system.sliceのprocessの分である。広げた後の2026-11-28の起動後約6時間では、`agents.slice`の`max`は0回、file pageの読み直しは35.5 GiB（1時間あたり約半分）、memory PSIのfullは累計5秒未満だった。上限で回収する層は`user.slice`へ移り（`max`が毎分約890回）、回収は待ちをほとんど生んでいない。

## ネットワーク

WSL は NAT モードで動かす。

- WSL の NAT（WinNAT）は、外側の port を 100 個ずつ区画で確保する。新しい flow が区画を使い切ると、次の区画を確保させたその flow の最初の packet が捨てられる。2026-11-27 の pktmon では、捨てた理由は `IPSNPI client drop` で、場所は Windows の TCP/IP が WSL 側から受け取った直後だった。捨てた主体の名前は記録に出ないが、そのたびに外側の port が次の区画へ飛んでいた。落ちる割合は新しい flow の約 1% で、TCP は SYN の再送で約 1 秒遅れ、公開 resolver を直接引いていた名前解決は glibc の待ちで 5 秒止まっていた。Windows 自身の接続では 1,000 回中 0 回だった。
- WSL の名前解決は systemd-resolved がキャッシュし、上流には WSL の DNS tunneling（`10.255.255.254`）を先頭に置く。DNS tunneling は hvsocket で Windows の DNS client へ渡すので WinNAT を通らず、上の計測でも取りこぼしが無かった。
- `nixos` host が公開 resolver を後ろに残すのは、DNS tunneling が応答しなくなった 2026-09 の障害に備えるためである。resolved は UDP で 5 秒応答が無いと次の上流へ切り替え、以後はその上流を使い続ける。切り替わっている間は Windows と VPN の DNS 設定が効かない。
- mirrored モードにすれば WinNAT を通らなくなるが、まだ採らない。WSL 2.7 では、動的ポートが細切れだと Linux 用のポートを予約できず、ネットワークの無い状態へ戻る（3.0.4 で修正）。また、Realtek の NetAdapterCx の NIC で TCP が通らない報告（microsoft/WSL#40998）と、VPN のアダプターを足したときに止まる報告（#41622）が、まだ閉じていない。試すのは、WSL を 3.0 系に上げた後に、作業中の session が無い時にする。
- Windows の TCP/IP、DNS client、有線 NIC は OS の既定値で使い、このrepoは書き換えない。2026-11-27 に、次の古い調整を既定値へ戻し、有線 NIC の IPv6 を有効に戻した。
  - `MaxUserPort=15000`。動的ポートを 1024〜15000 にし、WinNAT の区画が 3469〜3668 と 8978〜10278 の開発用ポートを塞いでいた。
  - DNS client の否定キャッシュの無効化、`Tcp1323Opts`、`EnablePMTUBHDetect`。
- IPv4 は光BBユニットが IPv6 の上へ包んで運ぶので、経路の MTU は 1460 になる。PMTU の探索と MSS の書き換えが効いているため、MTU は変えない。

## 仮想 disk と page file

- WSL の root（`ext4.vhdx`）は D: の QLC の SATA SSD（1 TB）にあり、C: は NVMe の SSD（512 GB）である。root の ext4 は discard なしで mount し、消した領域は保守の時間に回収する（[運用](operations.md#仮想-disk-の容量回収)）。
- root の disk は、一度に渡す要求を 8 件に絞り、残りを kernel の BFQ に並べ替えさせる（`workstation/storage/module.nix`）。WSL の kernel は書き込みの量を絞る仕組み（WBT）を持たず、仮想 disk は要求を 1,900 件まで受け取るので、build や DB の書き込みが溜まると、後から来た読みがその全部を待つ。2026-12-31 には書き込み約 1,060 件の後ろで読みが平均 25.8 秒待っていた。同じ書き込みの負荷をかけた計測で、4 KiB の読みの p90 は 3.8〜4.0 秒から 0.12〜0.15 秒になり、書き込みの速さは変わらなかった。代わりに、空いた disk での並列 32 の乱読は毎秒約 11,700 回から 4,300〜5,600 回に減る。root を NVMe に移したら要らない。
- 仮想 disk は回転する disk と名乗るので、kernel は先読みを 8 MiB にする。同じ unit で SSD の既定の 128 KiB へ戻す。cache に無い rustc を起動する計測（他の作業が動く中で 3 回ずつ）で、disk から読む量は約 340 MB から 176 MB に、時間は 6.3 秒以上から 2.8〜5.3 秒になった。
- Windows の page file は C: に置く。自動管理の Windows は D: を選んでいて、Windows の paging（WSL の VM の memory の追い出しを含む）が VHDX と同じ disk で WSL の I/O と競合していた。2026-11-28 に C: のシステム管理サイズへ移した。

## 記憶と知識

Hindsightの検索は機能するが、使い方に問題があった（古い決定が新しい決定より上位に返る、毎回の注入に3〜5秒かかる、必ず守るべき決定を確率的な検索に置いていた）。現在の使い方は次のとおり。

- 必ず効かせる決定は文書に置く。利用者の方針は`agents/AGENTS.md`、projectの決定はそのprojectの文書。
- 記憶の検索はsessionの最初の依頼と、明示的な要求のときだけ行う。
- 決定を保存するときは、上書きされる古い記憶を失効させる。
- agentが作業中に気付いた知見はその場で保存し、見過ごした知見は日誌の事後抽出が拾う。日誌は記事（agent-journal）と記憶の両方へ書く。

## 自身の検証

`nix flake check --keep-going`が、format、lint、shellcheck、hostの評価、残したscriptの振る舞い検査を実行する。CIも同じ。`--keep-going`が無いと、最初に失敗した検査で止まり、残りの失敗が次の実行まで分からない。
配備の成立は、build、`dotfiles-rebuild`、`dotfiles-doctor`、新しいsessionでの方針・skill・MCP・LSPの利用で確かめる。検査の合格は、利用者の仕事が良くなったことの証拠にはならない。
