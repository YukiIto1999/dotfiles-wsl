# 運用

作業中に読む手順をまとめる。構成の理由は[設計](design.md)、秘密情報は[secrets](secrets.md)と[SOPSの鍵](sops-enrollment.md)、データの引継ぎは[データの復旧](recovery.md)にある。

## 新しいPCへの導入

[Windows の準備](windows.md)で NixOS-WSL を起動する。以降は `nixos` ユーザーで作業する。別の PC で過去の記憶やノートも使うなら、先に[引き継ぐデータ](recovery.md#復旧対象)とバックアップを確認する。

### 1. 構成を選んで公開リポジトリを取得する

| 指定する名前 | 用途 | 初回に必要なもの |
|---|---|---|
| `public` | NixOS、Home Manager、Docker、開発道具、OMP と agy、標準とスキル。個人の Git 設定、GitHub MCP、Hindsight なし | 公開リポジトリへの接続 |
| `personal` | 公開構成に本人の Git 設定、GitHub MCP、モデルの初期設定、Hindsight、日誌とノートのリポジトリを追加 | その PC の新しい鍵と、登録に使う復旧鍵 |
| `nixos`、`tcs-a295` | 登録済みの機体の復旧専用。前者は定時処理と Windows のノート連携あり。後者は `account` 構成で、本人の認証と記憶を使うが日誌とノートは取得しない | 対象機体の鍵、または新しい鍵の登録 |

新しい PC には既存機の名前を流用しない。`public` と `personal` には追加ドライブ、機体固有のメモリ上限、日誌の自動送信を設定していない。`public` は新規構築用で、既存のホームから以前の鍵や履歴を消す機能ではない。

```bash
export NIX_CONFIG='experimental-features = nix-command flakes'
nix run github:YukiIto1999/dotfiles-wsl#bootstrap -- personal
cd ~/environment/dotfiles-wsl
```

以降の例は `personal`。公開構成なら `public` に置き換える。すでに手元にこのリポジトリがあれば、そのルートで `nix run .#bootstrap -- personal` としてもよい。取得先は `~/environment/` の `dotfiles-wsl` と `architecture-standard`。どちらも既存のチェックアウトは更新しない。手元の版が古ければ、ローカルの作業と取得元を確認してから自分で更新する。

#### 機体の役割を選ぶ

共通の `personal` のまま使うなら次の手順へ進む。機体名、WSL の登録名、資源や担当する処理を変えるなら、`hosts/<機体名>.nix` に差分を置く。例えば次は本人用で、別の WSL 登録名を使い、記憶の収穫だけを有効にする構成。公開構成なら `./public.nix` を使い、本人の認証を要する処理は指定しない。

```nix
{
  imports = [ ./personal.nix ];
  dotfiles.workstation.wsl.distroName = "NixOS-Laptop";
  dotfiles.knowledge.harvest.enable = true;
}
```

資源やドライブの指定が必要なら `hosts/hardware/<機体名>.nix` に置き、`imports` に `./hardware/<機体名>.nix` を加える。既存の `nixos.nix` をそのまま取り込むと、容量の指定だけでなく日誌の送信なども引き継いでしまう。

| 担当 | `hosts/<機体名>.nix` で選ぶもの |
|---|---|
| 日誌の作成・送信 | `dotfiles.knowledge.journal.enable = true;`。日誌のファイル名には既定で機体名を使う |
| 記憶の収穫 | `dotfiles.knowledge.harvest.enable = true;`。日誌とは別に選ぶ |
| 依存の取り下げの定時検査 | `imports` に `./roles/contract-generator.nix` を加える |
| ノートの利用、同期、バックアップ | `dotfiles.workstation.wsl.notes` の [3 項目と保存先](windows.md#windows-のノート)を指定する |
| リリースへの署名 | `dotfiles.toolchain.tcsOcrReleaseSigning = true;`。署名を担当する機体に限る |

新しいファイルを信頼できる環境で検査してコミットし、新しい PC のチェックアウトに反映する。`nix run .#bootstrap -- <機体名>` からはその名前を使う。役割を移す場合は、まず送信や同期を無効にした状態で[データを復旧](recovery.md)する。旧機の定時処理を止めたことを確認してから、新しい機体の処理を有効にする。

### 2. 鍵を登録して最初の世代を作る

**公開構成では鍵の登録を飛ばす。** 本人用では [SOPS の鍵](sops-enrollment.md#新しいhostの登録)に従い、`dotfiles-sops-check --key <host-id>` でこの PC 固有の鍵と復号を検査する。`personal` は PC ごとに異なる ID、それ以外は機体名を指定する。以前の PC から秘密鍵をコピーしない。復旧鍵がなければ、登録できるまで公開構成を使う。

最初の適用だけは作業中のファイルも入る。鍵の登録以外の変更がなく、選んだ機体の構成でよいと確認してから実行する。Git はこのコマンドの間だけ用意する。チェックアウトを読むプロセスは root にしない。

```bash
nix shell .#git -c git status --short
# 鍵の登録以外の変更があれば、ここで止める。
nix shell .#git -c nixos-rebuild boot --sudo --flake .#personal
```

作業中のセッションを閉じ、停止してよいことを確認したら Windows から対象だけを再起動する。`NixOS` は実際の登録名に合わせる。

```powershell
wsl.exe --terminate NixOS
wsl.exe --distribution NixOS --user nixos
```

### 3. 本人確認、残りの取得、点検

1. 本人用で鍵を登録した場合は `~/environment/dotfiles-wsl` で `.sops.yaml` と `secrets.json` の登録差分だけを一緒にコミットし、`dotfiles-rebuild` でそのコミットを適用する。ほかの PC で同じ暗号文を使うには、承認を得てから変更を共有する。
2. 本人用では `gh auth status` で GitHub の認証を確認する。トークンは SOPS から配るため `gh auth login` は使わない。公開構成では本人の Git の身元も配らない。コミットするなら対象リポジトリで `git config user.name` と `git config user.email` を設定する。
3. `dotfiles-bootstrap personal --finish` を実行する。本人用では `~/environment/agent-journal` と `~/environment/obsidian-scripts` を取得する。ノート本体の復元、同期とバックアップの開始は[別の操作](windows.md)。リポジトリを取得しただけでは始まらない。
4. OMP は `/login`、agy は[専用のログイン](tools.md#antigravity-cliagy)で、利用するサービスに本人がログインする。OMP の `/mcp` と実際の対話で接続を確認する。復元するデータがあれば、[復旧対象ごとの成功条件](recovery.md#復旧対象)も確認する。

`--finish` は取得に成功すると `dotfiles-doctor` を実行する。`FAIL` は案内に従って解消し、`WARN` はその機体で必要か判断する。再点検は `dotfiles-doctor`。点検はログインの有効性、外部への送信、履歴の復元までは試さない。`nixos` を復旧する場合は定時の照合先 `~/projects/libraries/contract-generator` も取得する。初回は同リポジトリの `CONTRIBUTING.md` に従い `devenv shell` で `npm ci` と `npm run prepare:native` を済ませる。

### 再実行と失敗時の扱い

`dotfiles-bootstrap <機体名> --check` は配置だけを通信なしで確認する。`--finish` は指定した機体で起動した後に使う。どちらも `pull`、ブランチの切り替え、リモートの書き換えはしない。取得先に別のリポジトリ、通常のディレクトリ、リンクがあれば、内容を確認して自分で退避する。途中で止まっても取得済みのものは残る。同じコマンドをやり直せば足りないものだけ取得する。

終了コードは `0` が成功、`1` が未設定・失敗（点検の `FAIL` を含む）、`2` が引数の誤り、`3` が一部を取得した後の取得失敗、`130` が中断。結果は標準出力、取得できなかった場所と対処は標準エラー出力に出る。

## 変更と適用

1. checkout で変更し、[この開発機での検査](../CONTRIBUTING.md#検証)を通して commit する。
2. `dotfiles-rebuild` を実行する。既定では commit 済みの HEAD を build して切り替える。共有 checkout に他 session の未 commit の変更があっても入らない。未 commit の変更を試すときは `--worktree` を付ける。
3. 表示された closure の差分と、WSLの再起動が必要かの案内を確かめる。`/etc/wsl.conf` が変わったときだけ、作業中の session が無い時に `wsl.exe --shutdown` する。
4. service、timer、slice の宣言を消す変更では、switch がそれらを止める。slice を止めると、その中で動いている command（他 session の build や検証）も止まる。slice を消す、または名前を変えるときは、[slice の廃止と復旧](#slice-の廃止と復旧)の手順で二段階に分ける。

| 目的 | command |
|---|---|
| build だけして差分を見る | `dotfiles-rebuild build` |
| 次回のWSL起動で切り替える | `dotfiles-rebuild boot` |
| 直前の世代へ戻す（[戻す前の確認](#slice-の廃止と復旧)） | `dotfiles-rebuild rollback` |

方針（`agents/AGENTS.md`、`agents/RULES.md`）と local skill（`agents/skills/`）の本文は、編集すれば次の読込から効く。checkout への link なので、`dotfiles-rebuild rollback` では戻らない。本文は、その変更の commit を `git revert` して戻す。skill を追加・削除したときと、Nix の宣言を変えたときだけ rebuild する。

### slice の廃止と復旧

中が空だと確かめてから宣言を消しても、確認から停止までの間に入った処理は止まる。切替は終了ステータス 0 で終わるので、処理を失ったことは切替の結果からは分からない。

廃止は次の順に進める。

1. 新しい slice の宣言を足す commit と、起動先を新しい slice へ移す commit を分けて作り、古い宣言は残したまま `dotfiles-rebuild` する。古い slice で動いている処理はそのまま続く。
2. 古い宣言を消す commit は、WSL を再起動する直前まで HEAD に入れない。HEAD に入れた後は、`boot` を選んでいても、別の変更のための `dotfiles-rebuild` が古い slice を止める。
3. 利用者が再起動を決め、すべての session の作業が終わったら、消す commit を入れて `dotfiles-rebuild boot` を実行し、続けて `wsl.exe --shutdown` する。再起動までの間は `switch` と `test` を実行しない。再起動を延期するときは、消す commit を `git revert` して `dotfiles-rebuild boot` をやり直す。
4. 起動後に `systemctl --user show <新しい slice> -p MemoryMax` などで上限を確かめ、起動先から処理を一つ動かして、`systemctl --user status <新しい slice>` にその処理が入ることを見る。system の slice なら `--user` を外す。

廃止した名前を `--slice` に渡しても、systemd は上限の無い slice を作って起動を成功させる。起動先を書き残した箇所がないか、手順 2 の前に宣言と script を検索する。

`rollback` も同じ条件で処理を止める。前の世代に無い slice は、使用中でも止まる。戻す前に、消える unit を次の command で調べる。`dry-activate` は user の unit を表示しないので、この確認には使えない。

```sh
next=/nix/var/nix/profiles/system-<世代>-link   # 戻す先。build した世代なら dotfiles-rebuild build が最後に出す path
for scope in system user; do
  comm -23 <(ls /run/current-system/etc/systemd/$scope) <(ls "$next/etc/systemd/$scope")
done
```

slice が出たら `rollback` を使わず、起動先を移した commit だけを `git revert` して `dotfiles-rebuild` する。新旧両方の宣言が残るので、どちらの slice の処理も続き、新しい処理は元の slice に入る。古い宣言を消した後なら、消した commit も先に `git revert` する。起動不能などで世代ごと戻すしかないときは、出た slice の処理が失われることを利用者に伝えてから戻す。

## 更新

- flake input: `nix flake update [INPUT]` → [検査](../CONTRIBUTING.md#検証) → commit → `dotfiles-rebuild`。
- OMP と agy: `dotfiles-omp-update.timer` と `dotfiles-agy-update.timer` が毎日 profile（`~/.local/state/nix/profiles/omp`、`~/.local/state/nix/profiles/agy`）を llm-agents.nix の最新へ更新し、起動確認に失敗すれば元へ戻す。手動では `systemctl --user start dotfiles-omp-update.service`（agy は `dotfiles-agy-update.service`）。OMP の版が変わると、auth broker も同じ版で起動し直す。profile が無い間は flake input `llm-agents` の固定版で起動する。agy の自己更新は止めている。
- architecture-standard の skill: agent が本文を読む checkout（`~/environment/architecture-standard`）へ link しているので、checkout の更新がそのまま次の読込から効く。

## 長い仕事と中断からの再開

- **記録だけを読むとき**: 会話ファイルのパスを `file` に入れ、`LESSSECURE=1 LESSHISTFILE=- less -- "$file"` で読む。`q` で閉じる。`omp -r` も会話に記録を追加し、その後の自動復旧に影響することがある。送信、課金、登録などの途中で切れたら、まず反映先を確認する。結果が分からなければ、再送も別の担当への依頼もしない。
- **切断した仕事を続けるとき**: 元の処理が終わり、実行中だった操作が繰り返されてもよいと確かめてから、Orca で元のペインを開くか、作業ディレクトリで `omp --restore` を実行して会話を選ぶ。端末で `omp --resume <session file>` とだけ打っても、この環境では `--restore` に変わり、未完の操作が自動で続くことがある。
- **別のプロファイルの会話を続けるとき**: ファイルだけを渡すと、既定の認証先を引き継いで起動に失敗することがある。上の再開条件を確かめ、たとえば `~/.omp/profiles/work/` の下の会話なら、端末で `omp --profile work --restore "$file"` と指定する。既定のトークンを別のプロファイルにコピーしない。
- **進行中の指示を取り消すとき**: 訂正を Enter で送るだけでは、先の応答に含まれる操作が始まることがある。先に Esc で止める。親の待機が終わっても、子や実行中のコマンドは続くことがある。取り消す対象の終了と反映先を確認してから訂正を送る。
- **一つの目的に、何度も返答を区切る仕事を任せるとき**: `omp --goal "<目的>"` で始めるか、session の中で `/goal <目的>` と打つ。目的を満たしたと agent が確かめるまで、返答が終わっても次の仕事へ進む。`/goal pause`、`/goal resume`、`/goal drop` で止める、続ける、やめる。push や deploy の前の確認は goal の中でも残る。一度の返答で終わる仕事には要らない。
- **新しい session へ引き継ぐとき**: 同じ project で続きを頼むだけでよい。agent は `work/` の作業記録にある要求を読み、commit と反映先の実物に照らして、残りから始める。途中で要求を変えたら、変えたことだけを伝える。

## Rust のビルド容量

開発ビルドでは差分コンパイルを無効にし、デバッグ情報はバックトレース用のファイル名と行番号に絞る。テストも個別の指定がなければこの設定を継承する。変更のない依存クレートは引き続き再利用できる。

- 同じクレートを繰り返し編集するときは `CARGO_INCREMENTAL=1 cargo test` で差分コンパイルを有効にできる。
- 変数をデバッガで調べるときは `CARGO_PROFILE_DEV_DEBUG=full cargo build` または `CARGO_PROFILE_TEST_DEBUG=full cargo test` を使う。

この開発機の `$CARGO_HOME/config.toml` は `Cargo.toml` の `profile.dev` にある `incremental` と `debug` より優先される。プロジェクトで別の値を使うには、プロジェクトの `.cargo/config.toml` で指定する。

設定を変えてビルドしても、旧設定の成果物は残ることがある。大きなプロジェクトでは再ビルドの前に空き容量を確認する。

## 仮想 disk の容量回収

root の ext4 は discard なしで mount し、定期の fstrim も動かさない（[データの復旧](recovery.md)）。WSL の中で消した領域は `ext4.vhdx` の中で使用中のまま残るので、Windows の drive の空きは増えず、SSD もその領域を空きとして扱えない。空きの少ない QLC の SSD では、これが書込みの遅さと摩耗につながる。
全 session の作業が終わった保守の時間に、管理者の PowerShell で次を実行する（`NixOS` は host の `dotfiles.workstation.wsl.distroName`）。終わるまで WSL は使えない。2026-11-28 の実行では、786 GiB の VHDX が 666 GiB になるまで約 53 分かかった。

```powershell
wsl.exe --manage NixOS --compact
```

WSL は distribution を止めて圧縮中として固定し、VHDX を VM に繋いで fsck の discard で ext4 の空き block を解放してから、Windows 側で VHDX を compact する。固定している間は起動の要求を断るので（WSL の `LxssUserSession.cpp` では、instance を作る `_CreateInstance` が必ず `_EnsureNotLocked` を通る）、Orca や Chrome の browser relay 拡張が繋ぎ直しても VHDX を奪えない。WSL の中で先に fstrim を実行する必要もない。
command が失敗したら、表示された error を記録し、`wsl.exe --list --verbose` で distribution が `Stopped` に戻ったことを確かめてから、同じ command をもう一度実行する。二度目も使用中で失敗するなら、WSL 以外の process（backup や検索の index など）が VHDX を開いている可能性があるので、`Get-WinEvent -LogName Microsoft-Windows-VHDMP-Operational -MaxEvents 50` で失敗の時刻と状態を確かめる。

`wsl.exe --shutdown` の後に `diskpart` で compact する手順は使わない。2026-11-28 には、停止の 6 秒後に WSL が VM を起動し直して VHDX を繋ぎ、diskpart の `attach vdisk` は使用中で失敗した。起動し直した主体は記録に残らなかった。

sparse VHD（`wsl.exe --manage <distro> --set-sparse true`）は使わない。WSL 2.5.6 以降はデータ破損の恐れを理由に `--allow-unsafe` なしでは拒み、sparse の file は compact できない。

## 不調の調べ方

まず `dotfiles-doctor` を実行する。各項目は対処の操作を示す。

- **新しい WSL 端末が開かない・固まる**: `dotfiles-doctor` の `vmbus_alloc_ring` と `stuck Relay` を見る。連続した空きメモリが足りず、新しい接続を待ち続けている場合がある。`unchanged` は会話記録が 3 日以上更新されていないという意味で、作業が止まったとは限らない。持ち主が実行中の処理、子、承認待ち、送信先への反映を確認するまで閉じない。WSL の再起動はすべての仕事が終わってからにする。Windows Update の停止は WSL 側からは操作しない。
- **処理が遅い・メモリが足りない**: `PSI avg60` は直近 60 秒の待ち時間の割合の移動平均。`some` は一部でも、`full` は全ての実行可能な仕事が待たされた時間を示す。メモリか I/O の `full` が 10% 以上なら `WARN` が出る。CPU の `some` は空き時間だけを使う分析でも上がる。待たされた側が原因とは限らない。`systemd-cgtop -m` でメモリ、`systemd-cgtop -i` で読み書きの多い単位を探す。
- **上限と強制終了を調べる**: WSL の `available` に余裕があっても、`user.slice` の中で `agents.slice` とビルドなどの `user-workload.slice` が同じ枠を使う。メモリとスワップは使用量と上限（`max` はその階層では無制限、`unknown` は取得不能）。`oom_kill` はカーネルによる終了の累計で、WSL は起動時から、各グループは作成時から子を含む。親子を足さず、発生前後で増えたかを見る。`systemd-oomd` による停止は別に `journalctl -b -u systemd-oomd` で確認する。[重い走行](tools.md#重い走行)は個別の scope に置く。
- **MCP の tool が使えない**: OMP が server を必要時に起動する（`/mcp` で状態を確認、`/mcp reload` で設定を読み直す）。GitHub の token は `/run/secrets` の file から server の起動時に読む。
- **WSL で名前解決が遅い・失敗する**: `resolvectl status` で今使っている上流（Current DNS Server）を見る。公開 resolver に切り替わっていれば、DNS tunneling が応答していなかったことを示す。`resolvectl statistics` でキャッシュの当たり、`resolvectl query <名前>` で応答の出所（cache か network か）と所要時間を確かめる。tunneling が戻っていれば `sudo systemctl restart systemd-resolved` で先頭の上流から使い直させる。
- **記憶が返らない・保存できない**: `dotfiles-doctor` が、初回の依頼と同じ経路で 8 秒以内に記憶が届くかを調べる。結果が空なら所要時間を確認できないため警告する。初回の導入時など、まだ記憶を保存していなければ異常ではない。失敗なら `systemctl status docker-hindsight.service`、時間切れなら `docker logs --since 10m hindsight` の `Reranking` の行で所要時間を見る。保存は Hindsight 自身の LLM 抽出を通るため、その provider の利用枠が尽きると `retain_failed` になる。
- **project の定時の照合が失敗する**: `journalctl --user -u dotfiles-check-<名前> -n 50`。`dotfiles.toolchain.projectChecks` が、commit の受入では判定しない外の状態（contract-generator では生成物が固定した依存の registry での取り下げ）を project の checkout で毎日照合する。終了 status 75 は registry が答えなかったことを示し、1 時間おきにやり直して、12 時間に 4 回の起動を超えたら失敗のまま次の定時の起動を待つ。それ以外の失敗は照合の内容の失敗で、直し方は project の CONTRIBUTING.md が持つ。直したら `systemctl --user start dotfiles-check-<名前>.service` で照合し直す。
- **OMP で `No API key` が出た**: [認証の経路と失敗箇所](#認証の経路と失敗箇所)を調べる。ブローカーの応答だけではログインの成否は分からない。
- **日誌・収穫が失敗する**: `journalctl --user -u dotfiles-agent-journal -n 50`。model の認証（401）か利用枠（429）かを区別する。401 は、OMP の認証 DB（`~/.omp/agent/agent.db`）に残った古い key が先に選ばれて起きることがある（2026-11 に OpenCode Go で発生）。古い資格情報を OMP の認証設定から外す。日誌の `attempt 1 of 3` の行は、model の応答が読めず（空、JSON でない、途中で切れた）、同じ入力を渡し直したことを示す。3 回とも読めなければその日は `no readable model output` で失敗し、次の起動が過去 7 日の未公開の日をやり直す。記憶の backend が答えないときは 30 秒おきに、一度の走行で 10 回まで送り直す。それでも答えなければ `unavailable` で失敗し、次の起動がやり直す。

### 認証の経路と失敗箇所

`dotfiles-doctor` は、ブローカーの応答と、起動時に接続先を受け取らなかった既定のセッションの PID を別々に示す。後者はブローカーの導入前や停止中に起動した可能性がある。別のプロファイルや明示した接続先には既定の認証情報を渡さない。

`No API key` が出たら、該当する OMP の PID で `dotfiles-doctor auth PID` を実行する。直近 15 分が対象。過去の障害は `dotfiles-doctor auth PID 2026-12-26T14:35` のように時刻を付けると前後 2 分を調べる。時差を省くと日本時間になる。PID が分からないときは `ps -C omp -o pid,tty,lstart` で端末と開始時刻を確認する。

指定した PID の `~/.omp/logs/omp.日付.PID.log` だけを読み、各エラーの直前 5 分以内の更新失敗を秒差付きで示す。会話とプロバイダーを照合できない記録は別に示す。同時刻でも別の処理の可能性があり、前段の失敗だけで原因は確定しない。終了値は調査完了が 0（原因不明を含む）、引数の誤りが 2、ログの欠落や読み残しが 3。通常の点検ではログを読まない。

ブローカー側は `journalctl --user -u omp-auth-broker --since '開始時刻' --until '終了時刻'` で時刻を合わせる。他の PID での無効化や中継側での失敗はこの診断では分からない。ログや環境変数を丸ごと転記せず、時刻、経路、処理の種類、失敗の種類だけを残す。

- 更新中の `database is locked` は DB の競合を示す。ブローカーが停止中なら `systemctl --user start omp-auth-broker` で起動する。直接接続のままなら作業が止まったところで該当するセッションだけを `omp -r <session file>` で開き直す。送信途中の操作は反映先を確かめてから続ける。
- 接続エラーなら通信の回復後に続ける。利用量の取得時の 429 や利用記録の保存失敗は、認証情報の失効を示さない。`invalid_grant` は更新元の拒否で、応答断や保存失敗の後にも起きる。失効とは断定せず、登録が無効なら該当するプロファイルで `/login` する。
- ブローカーを経由せずに起動するには `OMP_AUTH_BROKER_URL= omp` を使う。廃止するときは、接続中の仕事を終えてから `agents/module.nix` の宣言を外して `dotfiles-rebuild` する。どちらも同じ `agent.db` を使うため切り替えだけでは再ログインは要らない。
