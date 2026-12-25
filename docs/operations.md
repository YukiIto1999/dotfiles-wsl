# 運用

作業中に読む手順をまとめる。構成の理由は[設計](design.md)、秘密情報は[secrets](secrets.md)と[SOPSの鍵](sops-enrollment.md)、データの引継ぎは[データの復旧](recovery.md)にある。

## 新しいPCへの導入

1. Windowsで NixOS-WSL の公式 release（x86_64、このrepoと同じ 26.05 系列）を取得し、SHA-256 を照合して import する。登録名と保存先は空いているものを使う。

   ```powershell
   wsl.exe --import 'NixOS' 'D:\WSL\NixOS' .\nixos.wsl --version 2
   wsl.exe --distribution 'NixOS' --user nixos
   ```

2. 初期imageにはGitとflakeが無いので、一時的なshellで clone する。

   ```bash
   export NIX_CONFIG=$'experimental-features = nix-command flakes'
   nix shell nixpkgs#git --command bash
   mkdir -p ~/environment && git clone https://github.com/YukiIto1999/dotfiles-wsl ~/environment/dotfiles-wsl
   cd ~/environment/dotfiles-wsl
   ```

3. host を選ぶ。`hosts/<host>.nix` の file 名が host 名になる。新しい host は既存の file を写して、WSLの資源・drive・登録名を書き換え、信頼できる環境で commit しておく。
4. [SOPSの鍵](sops-enrollment.md#新しいhostの登録)に従って host key を作り、recipient に加える。復号できることを確かめてから次へ進む。
5. 手順2で開いた git 入りの shell で、利用者のまま最初の世代を作り、WSLを再起動する。root で checkout を読むと、git が所有者の違いを理由に拒否する。

   ```bash
   nixos-rebuild boot --sudo --flake ".#<host>"
   ```

   ```powershell
   wsl.exe --terminate 'NixOS'
   ```

6. 再ログイン後、enrollment の差分（`secrets/sops/assets/.sops.yaml` と `secrets.json`）を commit し、`dotfiles-rebuild` で HEAD を適用する。
7. `omp` を起動して `/login` で各providerへログインする（subscription の OAuth）。`gh auth status` で GitHub account を確かめる（tokenはsopsから配られる）。
8. `dotfiles-doctor` の FAIL が無いことを確かめる。WARN は表示された操作で対処するか、理由が分かっていれば残してよい。

Windows の `.wslconfig` はこのrepoからは書き換えない。`dotfiles-wsl-config` が表示する値を自分で反映する。

## 変更と適用

1. checkout で変更し、`nix flake check --keep-going` を通して commit する。
2. `dotfiles-rebuild` を実行する。既定では commit 済みの HEAD を build して切り替える。共有 checkout に他 session の未 commit の変更があっても入らない。未 commit の変更を試すときは `--worktree` を付ける。
3. 表示された closure の差分と、WSLの再起動が必要かの案内を確かめる。`/etc/wsl.conf` が変わったときだけ、作業中の session が無い時に `wsl.exe --shutdown` する。
4. service、timer、slice の宣言を消す変更では、switch がそれらを止める。slice を止めると、その中で動いている command（他 session の build や検証）も止まる。消す前に `systemctl --user status <slice>` で中の処理が無いことを確かめ、残っていれば宣言を一度残して、中が空になってから消す（2026-11 の切替で、他 session の走行が2つ止まった）。

| 目的 | command |
|---|---|
| build だけして差分を見る | `dotfiles-rebuild build` |
| 次回のWSL起動で切り替える | `dotfiles-rebuild boot` |
| 直前の世代へ戻す | `dotfiles-rebuild rollback` |

方針（`agents/AGENTS.md`、`agents/RULES.md`）と local skill（`agents/skills/`）の本文は、編集すれば次の読込から効く。checkout への link なので、`dotfiles-rebuild rollback` では戻らない。本文は、その変更の commit を `git revert` して戻す。skill を追加・削除したときと、Nix の宣言を変えたときだけ rebuild する。

## 更新

- flake input: `nix flake update [INPUT]` → `nix flake check --keep-going` → commit → `dotfiles-rebuild`。
- OMP と agy: `dotfiles-omp-update.timer` と `dotfiles-agy-update.timer` が毎日 profile（`~/.local/state/nix/profiles/omp`、`~/.local/state/nix/profiles/agy`）を llm-agents.nix の最新へ更新し、起動確認に失敗すれば元へ戻す。手動では `systemctl --user start dotfiles-omp-update.service`（agy は `dotfiles-agy-update.service`）。OMP の版が変わると、auth broker も同じ版で起動し直す。profile が無い間は flake input `llm-agents` の固定版で起動する。agy の自己更新は止めている。
- architecture-standard の skill: agent が本文を読む checkout（`~/environment/architecture-standard`）へ link しているので、checkout の更新がそのまま次の読込から効く。

## 長い仕事と中断からの再開

- **WSL の停止や強制終了で落ちたとき**: Orca で pane を開けば、落ちた turn の途中から続く。「続けて」と打つ必要は無い。端末から開くときは、その directory で `omp --restore` と打って一覧から選ぶ。落ちた時に動いていた操作は、もう一度走ることがある。送信、課金、登録のように繰り返せない操作の最中だったら、`omp -r <session file>` で続けずに開き、反映先を確かめるよう頼んでから続ける。終わっていた turn と、自分で止めた turn は動き出さない。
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

- **新しいWSL端末が開かない・固まる**: doctor の `vmbus_alloc_ring` と stuck Relay を見る。guest の memory に大きな連続領域が無いと、新しい接続の ring を確保できず Relay が待ち続ける。doctor が 3 日以上止まった session を名指しするので、閉じるか今の版で開き直して memory を空ける。直らなければ作業中の session が無い時に WSL を再起動する。Windows Update の停止は WSL 側からは操作しない。
- **memory が逼迫する**: `systemd-cgtop -m` で大きい cgroup を探す。agent の session は `agents.slice` の scope にあり、上限を超えるとその中で OOM が起き、systemd-oomd が pressure の高い cgroup を止める。session の scope が大きければ、重い子処理を抱えている。重い走行は自分の scope に置く（[tools](tools.md#重い走行)）。
- **MCP の tool が使えない**: OMP が server を必要時に起動する（`/mcp` で状態を確認、`/mcp reload` で設定を読み直す）。GitHub の token は `/run/secrets` の file から server の起動時に読む。
- **WSL で名前解決が遅い・失敗する**: `resolvectl status` で今使っている上流（Current DNS Server）を見る。公開 resolver に切り替わっていれば、DNS tunneling が応答していなかったことを示す。`resolvectl statistics` でキャッシュの当たり、`resolvectl query <名前>` で応答の出所（cache か network か）と所要時間を確かめる。tunneling が戻っていれば `sudo systemctl restart systemd-resolved` で先頭の上流から使い直させる。
- **記憶が返らない・保存できない**: `curl http://127.0.0.1:3111/health` と `systemctl status docker-hindsight.service`。保存は Hindsight 自身の LLM 抽出を通るため、その provider の利用枠が尽きると `retain_failed` になる。
- **project の定時の照合が失敗する**: `journalctl --user -u dotfiles-check-<名前> -n 50`。`dotfiles.toolchain.projectChecks` が、commit の受入では判定しない外の状態（contract-generator では生成物が固定した依存の registry での取り下げ）を project の checkout で毎日照合する。終了 status 75 は registry が答えなかったことを示し、1 時間おきにやり直して、12 時間に 4 回の起動を超えたら失敗のまま次の定時の起動を待つ。それ以外の失敗は照合の内容の失敗で、直し方は project の CONTRIBUTING.md が持つ。直したら `systemctl --user start dotfiles-check-<名前>.service` で照合し直す。
- **OMP の認証が失敗する・切れる**: doctor の auth broker の項目と `journalctl --user -u omp-auth-broker -n 50` を見る。broker が止まっていれば `systemctl --user restart omp-auth-broker` で起動し直す。止まっている間に始めた session は `agent.db` を直接使い、先に始めていた session は broker が戻れば続く。`/login` は broker を通して `agent.db` に保存され、ほかの session にも届く。broker を使わずに起動するときは `OMP_AUTH_BROKER_URL= omp` とする。broker をやめるときは `agents/module.nix` の宣言を外して `dotfiles-rebuild` し、broker につないでいた session を開き直す。どちらも login し直す必要は無い。
- **日誌・収穫が失敗する**: `journalctl --user -u dotfiles-agent-journal -n 50`。model の認証（401）か利用枠（429）かを区別する。401 は、OMP の認証 DB（`~/.omp/agent/agent.db`）に残った古い key が先に選ばれて起きることがある（2026-11 に OpenCode Go で発生）。古い資格情報を OMP の認証設定から外す。日誌の `attempt 1 of 3` の行は、model の応答が読めず（空、JSON でない、途中で切れた）、同じ入力を渡し直したことを示す。3 回とも読めなければその日は `no readable model output` で失敗し、次の起動が過去 7 日の未公開の日をやり直す。
