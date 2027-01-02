# 道具の使い方

この環境が用意する道具のうち、使い方に条件があるものを書く。agent は `agents/RULES.md` の案内でこの文書の該当節を読む。何が入っているかは `toolchain/module.nix`（CLI）、`agents/mcp/module.nix`（MCP server）、`agents/skills.nix`（upstream の skill）を読む。

## Browser

- 画面の確認と操作は OMP の標準 browser（Eval の `browser`）を使う。browser relay が有効なので、`app` を指定しない `browser.open` は利用者自身の Chrome（利用者の login と tab）を操作する。local の画面確認や調査は `app: "auto"` を渡して使い捨ての browser で行い、利用者の login が要る操作だけ利用者の Chrome を使う。`agents/rules/browser-relay.md` が、`app` の無い `browser.open` を一度止めて確かめさせる。
- 標準 browser の managed Chromium は Nix の Chromium である。omp の wrapper が `PUPPETEER_EXECUTABLE_PATH` で渡す。OMP は project の directory ごとに一つ起動し、tab は session と subagent で分け合う。自分が開いた tab は作業の終わりに閉じる。
- performance trace、Lighthouse、accessibility の診断は Chrome DevTools MCP（skill は `debug-optimize-lcp`、`a11y-debugging`）、JavaScript の heap snapshot の保持原因は memlab MCP（eval の `memlab`）で調べる。大きな snapshot は `memlab.snapshot_header` で大きさを見てから読み込む。
- Playwright MCP は置かない。OMP は標準 browser がある session で、名前や command が Playwright の MCP server を読み込まない。公式の解除方法は標準 browser を無効にすることだけで、両方は同時に使えない。Playwright の API で書く回帰 test は project の Playwright Test に置く。
- omp の package の `bin/omp` は、本体の library のために `LD_LIBRARY_PATH` を設定し、子 process もそれを継いだ。別の glibc で build された library を読み込んだ Chromium や qemu は、`GLIBC_2.xx not found` で起動できなかった。`omp` の wrapper は package の本体を直接起動するので、新しい session の command には渡らない。代わりに、OMP の音声出力（`say`）と Wayland の画面取得は使えない。古い session の bash で同じ error が出たら、`env -u LD_LIBRARY_PATH` を付けて起動する。

## Windows の画面

Web の確認は上の Browser で行い、Windows の app の実画面が要るときだけ次を使う。

| 対象 | 経路 |
|---|---|
| 利用者の入力と分けて動かす Windows の app | [Anode](https://github.com/skulitom/Anode/tree/v0.11.4) の Windows 子 session（seat）を WSL の `anode` CLI で操作する |
| 利用者の desktop で開いている既存の window | Orca の `orca computer`（skill `orca-computer-use`）で背景から操作する |

- seat は利用者と同じ Windows user の別の desktop で、file、account、network は共有する。security sandbox ではない。
- seat は複数の agent が共有する。`ANODE_AGENT_ID` を置いて `anode lease acquire` で lease を取り、返った token は `ANODE_LEASE_TOKEN` として環境変数だけで渡す（引数や log に書かない）。他の agent の lease は奪わずに待つ。終わったら自分が起動した app だけを閉じ、`anode lease release` で返す。`anode kill` は seat の全 app を閉じるので、自分専用と確かめた seat 以外で使わない。
- subcommand と出力の形は、導入済みの版の `anode guide --json` と `--help` に従う。`anode capabilities` で画面取得と入力が使えることを確かめてから操作する。screenshot の保存先は Windows 側の process が解釈するので、Windows から書ける path を渡し、WSL 側から開けることを確かめる。
- 導入: `nix build --no-link --print-out-paths .#anode-windows` で固定した公式配布物を取得する。`share/anode/` の archive、checksum、上流 installer を Windows の一時 directory へ copy し、`install.ps1 -PackagePath <zip> -ChecksumPath <SHA256SUMS> -Client None -NoPath` で利用者の `LocalAppData` に入れる。installer は WSL の UNC path から zip を展開できない。rebuild は Windows への書込み、RDP の変更、seat の起動を行わない。
- `anode doctor --json` が ready なら `setup` を省く。`setup` は RDP と Windows 子 session を有効にし、既存の接続を切り得るので、影響を示して承認を得てから行う。seat は `anode start --hidden --no-background-rendering` で始める。WSL からの MCP 初期化は成功を確認できていないため、MCP server としては登録していない。
- 既存の window は別の seat で開き直せない。`orca computer` は利用者の画面、keyboard focus、pointer を取らない背景の操作だけを使い、foreground が要る操作は理由を示して利用者の同意を得てから行う。Orca が起動していないときに Orca を起動しない。

## GitHub

- GitHub の account は三つあり、それぞれ MCP server `github-account-<n>`（eval の `github_account_<n>`）として読み書きできる。どの account がどの login かは `get_me` で確かめ、利用者の呼び方（「職場」「個人」など）と login の対応が分からなければ利用者に聞く。
- `gh` は既定で primary の account を使う。別の account で実行するときは、subshell で `GH_TOKEN`、`GITHUB_TOKEN`、`GH_HOST` を外し、`GH_TOKEN="$(gh auth token --hostname github.com --user <login>)"` をその subshell の command にだけ渡す。`gh auth login` と `gh auth switch` は使わない。
- HTTPS の Git は owner ごとに設定した account の credential を使う（[secrets](secrets.md#github-account)）。
- merge、branch や resource の削除は直前に確認する。

履歴を書き換えるときは、元の先端をローカルで復元できるように残す。`--force-with-lease=<ref>:<oid>` には参照ごとに、今回の操作の元にしたリモートの先端を指定する。A を B に整理するときの期待値は A、成功後に B から A に戻すときは B。応答が途切れたら再送より先に反映先を照合する。未反映の追記があれば、期待値だけを取り直さず、追記を取り込んで組み直す。

## Antigravity CLI（agy）

- `agy` は Google の Antigravity CLI で、Google AI プラン（個人のサブスクリプション）でログインして直接使う。Google の規約は、無改変の `agy` を対話、headless（`agy -p`）、ACP、別の harness からの tool や subagent として動かすことを許し、Antigravity の OAuth token を他の道具で使うこと、runtime の改変、外部の agent loop の推論役にすること、アカウントの共有を禁じる。違反は Antigravity の利用停止になり、異議申し立ては一度しか通らない。
- OMP の `google-antigravity`、`google-gemini-cli`、`antigravity-cli` の provider にはログインしない。前の二つは token を直接使い、`antigravity-cli` は agy のツールと既定の prompt を外して OMP の推論役にし、agy の token を OMP が更新する。OMP から Gemini を使うときは標準 provider の `google`（Gemini API の有料キー、[secrets](secrets.md)）を使う。
- 自動で回すときは、一本ずつ間を空けて実行する。外部の cron や並列の展開で大量に回さず、定期の実行は agy の `/schedule` を使う。大量の処理は Gemini API のキーで行う。プロキシ、複数のアカウント、他社の agy 向け plugin（token を読むもの、`--remote-debugging-port` を足すもの、agy の prompt を外すもの）は使わない。
- 方針（`AGENTS.md`）、skill、MCP server は `agents/` の宣言から `~/.gemini` へ配る。`~/.gemini/config/mcp_config.json` は生成物なので、`agy mcp add` と `/mcp` の有効・無効の切替は使えない。server は `agents/mcp/module.nix` に足す。
- agy の会話は、`/config` の Enable Telemetry を切らない限り Antigravity と model の改善に使われ、人がレビューすることもある。この設定は `settings.json` ではなく Google アカウントに保存されるので、Antigravity App と他の machine にも効く。切った後も、サービスの提供と安全のための利用は続く。AI クレジットの自動消費（Use AI Credits、`useG1Credits`）は既定で切れており、そのままにする。

## Context.dev

`context-dev-scrape <公開 HTTPS URL>` は、Context.dev の API で JavaScript 描画後の本文を取得する。通常の URL 取得で本文が空や画面の殻になったとき、または利用者が Context.dev を指定したときに使う。利用回数に枠があるので、同じ URL は一度だけ送る。非公開、認証付き、内部の URL は送らない（command も private な host を拒否する）。

## CI と秘密情報の検査

- GitHub Actions の構文と式は `actionlint`、workflow とローカル action の安全性は `zizmor --offline .` で調べる。構文検査だけでは権限や credential の扱いを判定できない。
- stage した差分の秘密情報は `betterleaks git --staged --validation=false --redact .` で調べる。履歴全体を調べるときは範囲を別に指定する。検出値を出力に残さず、credential を network へ送る検証は有効にしない。

## 重い走行

受入、solution 全体の build、全量のテスト、mutation、学習や自己対戦のループのように、数分以上 CPU かメモリを使う処理は、`heavy-run` で自分の scope を作って走らせる。セッションの scope（omp と同じ cgroup）で走らせると、メモリが尽きたときに systemd-oomd が scope ごと止め、会話も一緒に消える。

| 種類 | 置き場 | 譲り方 |
|---|---|---|
| 検証（受入、build、全量のテスト） | `agents.slice` | CPU はセッションの scope の 4 倍の重みで、検証どうしは対等。メモリは走行ごとの上限を超えると、その走行の中で OOM になる |
| 分析（mutation、全量の回帰、長い探索、学習と自己対戦のループ） | `agents-analysis.slice` | CPU は空いたときだけ使う。メモリは物理の 25% を超えると回収で待たされ、40% で分析の中で OOM になる |

```sh
# 検証。上限は project が記した山（README、入口の注）か前の走行で測った山の 1.5 倍
heavy-run verify --memory <上限> -- <command>
# 受入。今の作業木の内容を一時の clone で走らせる。入力を特定できた場合だけ合格を再利用する
heavy-run accept --memory <上限> [--reuse tree|refs/... [--reuse refs/...]... [--rerun]] -- <command>
# 分析。全体の時間の上限は置かない（負荷の下で測った所要があるときだけ --runtime <秒> を渡す）
heavy-run analysis -- <command>
```

- project の受入の入口（justfile、devenv の script）に `heavy-run` を埋めれば、agent が置き場を書き忘れても自分の scope に入る。heavy-run の scope の中から呼んだ heavy-run と、user の systemd が無い環境（CI、container）では scope を作らない。scope は `systemd-run` を手で書かずに heavy-run で作る。`--slice` を書かない scope は `app.slice` に入り、`agents.slice` の上限の外で利用者の app と取り合う。
- `accept` は、未コミットと追跡外の変更を含む今の内容（ignore したものを除く）を、作業木の兄弟の一時の clone に取り出す。worktree は登録しない。受入コマンドは、コピーを使う子やコンテナを終了させてから戻る。終了時と次の受入時に作成元と使用の有無を確かめて回収する。
  - 利用者の systemd があるときは、受入専用の scope に子が残る場合や終了を確認できない場合は、ロックが外れてもコピーを残す。常駐する子がいれば、終了後の次の受入まで残る。終了を確かめられない旧版のコピーも回収しない。
  - 入れ子の `heavy-run accept` は外側の作業場所で実行し、専用のコピーも scope も追加しない。scope の外に移った処理や、systemd のない環境でロックを引き継がない子は検出できない。
- 結果を左右する入力が分からない場合や、コミット履歴、環境変数、時刻、外部サービス、隣のリポジトリなどにも依存する場合は、毎回走らせる。プロジェクトの入口で入力を特定できる場合だけ `--reuse` を付ける。作業木の内容だけなら `--reuse tree`、比較元も使うなら `--reuse refs/remotes/origin/main` のように完全名で指定する。参照が複数なら繰り返す。指定した参照がなければ実行せず終了値 2 を返す。
- 指定した入力と作業木の場所、実行位置、システムの世代、メモリ上限、コマンドが一致するときだけ `~/.cache/heavy-run/accept/` の合格を再利用し、標準エラーに「再利用」と出力の場所を示す。前回の合格を取り消して実行し直すには同じ指定に `--rerun` を加える。取り消し前に始まった検証が後から合格しても、その結果は再利用しない。`--reuse` を付けずに `--rerun` を指定すると終了値 2 を返す。
- 別の受入も走る前提で、同時に仕事を増やす箇所を絞る。例えば `cargo build -j 1` はビルドの並列度だけを変える。テストや学習が独自に子を増やすなら、その実行側でも指定する。並行性そのものを検査する条件は変えない。初めは並列度 1 で、重なったときの完了時間とメモリの山を比べて案件ごとに決める。
- 入口が `heavy-run accept` を呼ぶなら、外から `verify` で包まない。内側の受入が作業用コピーと再利用を省いてしまう。並列度が合否に影響するなら、`--` の後のコマンドの引数に含める。環境から引き継いだ値は再利用の判定に入らない。
- [このリポジトリの検査](../CONTRIBUTING.md#検証)では、`heavy-run verify --memory 5` で Nix の評価側を囲む。`nix-daemon` が `user-workload.slice` で行うビルドはこの上限の外にある。`nix flake check --keep-going --max-jobs 1 --cores 1` で、今回のローカルビルドを同時に一つまでとし、各ビルダーに `NIX_BUILD_CORES=1` を渡す。これを使わないビルダーや別の呼び出しの並列度は変わらない。
- 優先度は slice と scope の重みで分ける。`nice` が効くのは同じ cgroup の中の process どうしだけ。
- 走行はすぐ始める。load average は CPU を空いたときだけ使う分析の process も数えるので、混み具合の目安にならない。並んだ走行が CPU を取り合って時間に依存するテストが落ちたら、そのテストの欠陥として直す（錠と空きの待ちを置かない理由は[設計](design.md#検証)）。
- scope の中の process は呼んだ shell の子のままなので、omp の bash の job や service を止めると、scope の中まで止まる。omp が落ちたときは process が残っても、ファイルを書き込みで開く操作がすべて `Function not implemented` で失敗する（omp の bash が子に付ける seccomp の監視が消えるため）。数時間かかる受入は、下の「分析」の unit と同じ形で `--slice=agents.slice` に置き、その中から `heavy-run` を呼ぶ。unit を止めると、その中の `heavy-run` の scope も止まる。

### 分析

分析は、結果を読む者を決めてから始める。読む者は、完了の報告の前に読む自分か、作業の記録で回収を引き継ぐ続きの作業のどちらかで、どちらも決まらない分析は始めない。始める前に、問い（何を知りたいか）と結果の置き場を決める。差分に絞った分析は受入と並べて `heavy-run analysis` で始め、完了の報告の前に結果を読み、生き残った mutant のような項目は file ごとに数件へ絞って原因を確かめる。分析は受入の合否を決めないが、完了の報告には、読んだ結果か、読めなかった分析の名前と置き場を書く。

分析の量は変更に合わせて選ぶ（変更した行、指定したファイル、無作為の標本）。コード全体を毎回調べる分析（全量の mutation など）は走らせない。この機械には、数時間の走行を受け止める CPU、メモリ、ディスクの空きが無い。

止まった走行は、command が持つ出力か進みの途切れの打ち切りで止め、全体の時間の上限は置かない。固定の上限は、混んで遅いだけの走行を落とし、流し直しか検証の省略を生む。全体の上限が要るなら、負荷の下で測った所要から決めて `--runtime` で渡す。分析が長いときは上限を足さず、対象の広さ、同じ仕事の繰り返し、build などの固定費、他の作業との競合を profile と trace で切り分け、仕事の量を減らす。

build の出力のように書き込みの大きい出力は、走行が終わったら消す。ディスクの空きは cgroup の上限も systemd-oomd も守らず、自分の走行を止めても、書いた分の空きは戻らない。

session を越えて走る分析（学習や自己対戦のループなど）は、一時の unit で動かす。結果は着手時に決めた `work/YYYY-MM-DD-件名/` の中の `analysis/<実行名>/` に置く。日が替わっても作業フォルダは変えない。`agent-eval` の実行用コピーだけは指示が混ざらないように隔離先で動かし、結論を作業フォルダに戻す。

unit は session が終わっても止まらない。進みが途切れたら自分で止まる command だけを使う。作業記録に問いと結果の場所を書き、再開時に終了値と出力を読むまではその問いを未完了とする。

```sh
work=work/YYYY-MM-DD-件名
name=問いの短い名前-$(date +%Y%m%d%H%M%S)
run="$work/analysis/$name"
mkdir -p "$work/analysis" && mkdir "$run" &&
  printf '%s\n' '<問い>' > "$run/question" &&
  systemd-run --user --quiet --unit="analysis-$name" --slice=agents-analysis.slice \
    --same-dir -E PATH --expand-environment=no -- \
    sh -c '<command> > "$1/output" 2>&1; status=$?; echo "$status" > "$1/exit"; exit "$status"' sh "$run"
```

- `--expand-environment=no` が無いと、systemd が `$` で始まる語を起動の前に自分の環境で置き換え、shell の変数や `$?` が壊れる。起動の直後に `systemctl --user show "analysis-$name" -p ActiveState` で `active` か、`exit` が既にあることを確かめる。
- 回収は先に `systemctl --user show "analysis-$name" -p ActiveState -p Result` を見る。`active` なら未完了。`exit` があれば終わっていて、`output` を読む。止まっていて `exit` が無ければ打ち切りか取り消しなので、`Result`（`timeout` など）と `journalctl --user -u "analysis-$name"` で理由を確かめ、読んだ後に `systemctl --user reset-failed "analysis-$name"` で消す。
- unit は呼んだ shell の環境変数を `-E` で渡したものしか継がないので、devenv の中の command は `devenv shell -- <command>` で包む。
- `--runtime`（unit では `-p RuntimeMaxSec=<秒>`）を渡した走行は、上限に届くと子まで止まる（scope では exit 137）。打ち切った範囲は未分析として残す。
- 分析で見つかった具体的な欠陥は通常の修正へ戻す。結果は道具の出力から読み、終了 status だけで判定しない。
- disk の I/O は受入と分け合い、browser、port、一時 directory も分かれない。分析には共有の browser でなく自分で起動したものを使う。agents.slice 全体のメモリが尽きかけたときに分析を先に止める保証は無い。

## Linux の process と Nix の診断

syscall は `strace`、CPU の内訳は `perf`、停止位置と thread は `gdb` で見る。対象は自分が起動した process と利用者に指定された process に限る。`hyperfine` は CLI や build の所要時間を反復して比べる道具で、関数や syscall ごとの観測とは分ける。kernel の制限で計測できないときは、共通の sysctl を下げずに不足を報告する。

| 調べたいこと | 入口 |
|---|---|
| 評価された設定 | `nix eval` |
| file を提供する package | `nix-locate`（固定した索引なので、無結果を不存在とみなさない） |
| 世代の package 差分、含まれる理由、derivation の差分 | `nvd diff`、`nix why-depends`、`nix-diff` |
| 保存された build log | `nix log` |

## Semgrep

`toolchain/package/semgrep.nix` が Semgrep 1.180.0 を NixOS 向けに組み立てる。wrapper は `SEMGREP_SEND_METRICS=off` と `SEMGREP_ENABLE_VERSION_CHECK=0` を既定にし、metrics の送信と版の照会を止める。明示した環境変数はこの既定を上書きする。remote rule の取得を含む通信を遮断する仕組みではない。この版では QL rule が廃止され、binary は既定で走査されない。

## Explainer

`explainer`、`explainer-book`、`first-reader` の skill は原版のまま使い、script の実行環境（Node 24、Playwright 1.61.1 の Chrome headless shell、`@mizchi/vlmkit` 0.22.0）は `toolchain/package/explainer/` が固定する。原版の script を直接 `node` で動かさず、次の wrapper を使う。

| 入口 | 第1引数 | 原版の script |
|---|---|---|
| `explainer-build-html` | Markdown file の絶対 path（複数ページは後続の引数） | `skills/explainer/scripts/build-html.mjs` |
| `explainer-verify-doc` | 文書 directory の絶対 path | `skills/explainer/scripts/verify-doc.mjs` |
| `explainer-verify-book` | book directory の絶対 path | `skills/explainer-book/scripts/verify-book.mjs` |
| `explainer-figure-check` | 図 file の絶対 path | `skills/explainer/scripts/figure-check.mjs` |
| `explainer-vlmkit` | 原版 CLI の subcommand | `@mizchi/vlmkit` の CLI |

- 最初の四つは相対 path を exit 2 で拒否し、呼出しごとに `${TMPDIR:-/tmp}/explainer-runtime.XXXXXX` を作業 directory にする。report は出力に示された path から取り出す。
- `verify-doc.mjs` は文書の祖先にある `package.json` を依存の root にする。文書は project の package の外の専用 directory に置く。
- `verify-doc.mjs` は subprocess の exit を捨てて出力だけを照合するため、`VERIFIED` だけを実行の成功の証明にしない。手順を含む文書では、command ごとの exit と出力を自分で実行して確かめる。
- D2、TALA、ELK、TLC、Apalache などの backend はこの package に含まれない。

## 形式検証

取消、再試行、並行の順序、古い世代の結果のように、起こり得る順序が多くて具体例のテストで尽くせない性質に使う。一つの順序で再現できる不具合は、その順序のテストで足りる。利用者が `/skill:create-formal-verification-skill`（project の検証の手順を作る）、`/skill:maintain-formal-verification-skill`（実装の変更に合わせて直す）、`/skill:statechart`（状態遷移を図と検査にする）で呼ぶ。

`statechart` が使う `TLA2TOOLS` と `JAVA` は、この repo の `statechart` devShell が実行時にだけ渡す。TLA+ の model の directory で次を実行する。

```sh
nix develop "$HOME/environment/dotfiles-wsl#statechart" --command ~/.omp/agent/skills/statechart/scripts/statechart model.tla
```

合格だけでは、確かめたい場面が model の中で起きたことにならない。「取消の後に古い結果を反映しない」なら、「取消の後に結果が届かない」という性質も検査に掛け、そちらが反例で落ちる（遅れた結果が実際に届く）ことを確かめる。守る照合を model から外して、元の性質が反例で落ちることも確かめる。

SVG が必要なら、同じ devShell で `node --input-type=module` を実行し、`const { render } = await import(process.env.PELE_MODULE)` で Pele を読み込んで `render(source, options).svg` を得る。

## .NET の実行時診断

`toolchain/package/dotnet-diagnostics.nix` が Microsoft 公式の診断 CLI を三つ入れる。各 CLI は専用の .NET runtime で動き、project の `dotnet` や SDK の選択を変えない。

| 調べたいこと | CLI |
|---|---|
| CPU 使用率、GC、例外率の変化 | `dotnet-counters monitor` |
| 遅い処理の時間経過と内訳 | `dotnet-trace collect`（EventPipe の trace） |
| hang 中に各 thread が待っている場所 | `dotnet-stack report` |

- 採取を許された local の process に限り、対象と同じ user と `TMPDIR` で PID を指定して接続する。
- trace、metric、stack には内部情報が含まれ得る。保存するなら作業木の外に自分だけが読める directory（`0700`）を作り、`umask 077` で書く。trace は `--output` で保存先を明示し、生データを commit や共有の log に残さない。
- MSBuild の失敗や build の遅さは `msbuild` skill の手順で切り分ける。既存の `.binlog` の記録値、埋め込み source、import は Binlog MCP（server `binlog`）に絶対 path を渡して調べる。概要は `binlog_overview`、source は `binlog_search_files` と `binlog_files`、import は `binlog_imports` から辿る。log の解析に成功したことと、記録された build が成功したことを分けて返す。

## Aspire Dashboard

開発中に再現できる問題を、OpenTelemetry の log、trace、metric で調べるときだけ使う。常駐はせず、必要なときに前景で起動する。`toolchain/package/aspire-cli.nix` が Aspire 17.0.0 を固定し、`aspire-dashboard` が起動、資格情報、一時データを管理する。telemetry と更新確認は既定で止めている。

| command | 用途 |
|---|---|
| `aspire-dashboard run [--browser-token-stdin]` | 前景で起動する。Ctrl+C か `stop` で止めるとデータを消す |
| `aspire-dashboard status` | 受付可能なら 0、未起動なら 1、起動中なら 3 で終わる |
| `aspire-dashboard otel logs\|spans\|traces [option...]` | 公式の `aspire otel` で読む |
| `aspire-dashboard exec [--service NAME] -- COMMAND` | COMMAND の telemetry だけを Dashboard へ送る |
| `aspire-dashboard stop` | 別の端末から止め、削除の完了まで待つ |

- UI は `http://127.0.0.1:18888`、OTLP は gRPC が 18889、HTTP が 18890 で、loopback だけで受ける。lock で一つの instance に限る。
- `exec` と `otel` は受付可能になるまで拒否する。`run` の後は `status` が 0 になってから送信と読取を始める。background で `run` を起動した agent は、作業の終わりに止める。
- browser を使う場合は `--browser-token-stdin` の非表示 prompt に新しく作った 64 桁の16進乱数を入れ、`http://127.0.0.1:18888/login` に同じ値を入れる。値を引数や file に書かない。
- metric は Dashboard の UI の `Metrics` で見る。`aspire otel` は metric を読まない。OTLP を出さない app や、OTLP の設定を環境変数で上書きできない app は観測できない。

## Docker と test の container

- Testcontainers for .NET は Ryuk が後片付けする。Ryuk を無効にしない。Docker の応答が遅く、container の作成が上限（既定は 100 秒）までに返らないと、test は失敗し、遅れて作られた container と Ryuk が `created` のまま残る。
- testcontainers-rs は Ryuk を持たない。SIGINT と SIGTERM で止めた test の container は、crate の `watchdog` feature を有効にすれば消える（0.28.0 は container を一つずつ止めるため、test runner の猶予を超えると止まったまま残ることがある）。SIGKILL、abort、`static` に置いた container、起動の失敗では残る。
- `dotfiles-doctor` は、どちらの container も 6 時間より古いものを示す。走行中の test が使うものも入るので、`docker inspect` で持ち主と、その test が終わっていることを確かめてから消す。
- BuildKit の cache は、daemon の GC 設定（`workstation/docker/module.nix`）が上限まで回収する。停止した container と volume は自動では消さない。project のデータを含み得るためである。
- Docker は live-restore を有効にしている。rebuild などで dockerd が再起動しても、project が起動した container は動き続ける。
