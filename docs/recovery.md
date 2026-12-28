# データの復旧

**読み手:** 別PCへ環境を移す人と、設定だけでなく履歴や永続dataを復旧する運用者。

Gitと`flake.lock`は設定の正本であり、CLIの認証、Atuinの履歴、OMPのsession、Hindsightのvolume、host key、Windows設定は含まない。
`dotfiles-rebuild rollback`もこれらのdataを戻さない。
新規構築とgenerationの切替は[運用](operations.md)を使う。

root ext4では、作業中に走るdiscard（mount option）とfstrimを使わないことを要求する。
定期fstrimの無効化だけではdiscard無効の証拠にならず、WSLがrootをdiscard付きでmountしたhostはこの要件を満たさない。
稼働中に自動remountやVHDの容量回収を行わない。容量回収は全sessionの作業が終わった保守時に`wsl.exe --manage <distro> --compact`で行う。WSLがdistributionを止めた状態で空きblockを解放してからcompactする（[運用](operations.md#仮想-disk-の容量回収)）。

## 復旧対象

| 対象 | 所在と扱い | 成功条件 |
|---|---|---|
| 設定 | commit済みcheckoutと`flake.lock` | 対象hostの評価と適用が成功する |
| Agent CLI | OMPの`~/.local/state/nix/profiles/omp`の世代。無ければ`flake.lock`の固定版 | OMPの版を確認し、実際に起動する |
| 認証 | OMPの認証DB（`~/.omp/agent/agent.db`）、SOPSのruntime配備物。auth brokerのtoken（`~/.omp/auth-broker.token`）は、無ければbrokerが作り直す | 新しいhostで`/login`し直し、providerへの接続を確認する |
| Atuin | `~/.local/share/atuin/`と`~/.config/atuin/`。history DB、record DB、keyを含む | 既知の履歴を検索でき、同期が無効である |
| OMP | 同じ機体の復旧では `~/.omp/agent/` 全体。別 PC へ移すのは会話記録だけ | 引き継いだ会話を開け、新しい会話も始められる |
| project memory | Dockerの`hindsight-data` named volume | 既知の保存済み文書を同じproject scopeで取得できる |
| 日誌と解説資料 | 日誌の共有済みの分は `agent-journal` から取得。手元だけの変更と Git 管理外の `~/environment/explainers/`（読者ペルソナを含む）は別途退避 | 最新の日誌と必要な解説資料が開ける |
| ノート | `obsidian-scripts` が持つのは導入手順と設定。ノート本体、バックアップ、Windows の鍵は[Windows の準備](windows.md)に従い、同期を有効にする前に復旧 | 既知のノートが開き、バックアップを読める |
| host key | `/var/lib/sops-nix/key.txt` | 所有者とmodeを満たし、当該hostの暗号文を復号できる |
| Windows | distribution登録名、`.wslconfig`、Windows上のrepositoryと追加drive | 登録名と資源を確認し、URL、file、directoryの相互操作を実行できる |

home、DB、volumeには秘密情報や個人情報が含まれるため、backupは暗号化された外部媒体へ保存する。
Git、`work/`、公開artifactへdata本体や復号鍵を置かない。
別PCで新しいhostとして併用する場合は、既存host keyを共有せず、新しい鍵を登録してCLIを再認証する。
同一hostの災害復旧と、別identityを持つ新規hostの構築を混ぜない。

## 個別のdataの移行

別 PC に必要なものだけを移す。設定は Git から構築し、[新しい鍵を登録](sops-enrollment.md)して各 CLI にログインし直す。
`agent.db` などの認証 DB、OAuth トークン、機体の識別子、秘密情報の保管庫や鍵はコピーしない。
会話本文やツールの出力、解説資料、記憶にも個人情報や秘密が含まれうる。内容を確認し、自分の PC 間でだけ扱う。
以下の tar 自体には暗号化も署名もない。暗号化済みの外部媒体を使い、確認が済むまで元を残す。
移行後は不要な一時コピーを保管し続けない。

### OMP の会話記録と解説資料

両方の PC で同じ版の `dotfiles-migrate` を使う。配備前であれば、入力とビルドに必要なものが手元にそろった checkout で `nix run --offline .#migrate --` に続けて同じ引数を渡せる。
両側とも OMP と資料を編集するツールを終了し、通常の WSL の Bash から本人の権限で実行する。
`/mnt/transfer` は自分だけが使える、ハードリンク対応の暗号化済み媒体のマウント先に置き換える。

- `sessions` は `~/.omp/agent/sessions/` のプロジェクト別の会話記録（`.jsonl`）と、同名のディレクトリにあるサブエージェントの記録。作業用ディレクトリやログ、添付ファイルは含めない。
- `explainers` は `~/environment/explainers/` の読者ペルソナ、図などを含む通常ファイル。空ディレクトリは移さない。

次は会話だけを移す例。資料も必要なときだけ、`sessions` を `explainers`、`sessions.tar` を `explainers.tar` に替えて別に実行する。旧 PC で最初のコマンドの対象と件数を確認してから、次のコマンドで書き出す。

```bash
dotfiles-migrate export sessions /mnt/transfer/sessions.tar
dotfiles-migrate export sessions /mnt/transfer/sessions.tar --apply
sha256sum /mnt/transfer/sessions.tar
```

既存の tar は上書きしない。シンボリックリンクがあれば拒否する。リンクをすべて除外してよい場合だけ、`export` のプレビューと実行の両方に `--omit-unsafe-links` を付け、除外一覧を確認する。ハードリンクや特殊ファイル、壊れた会話記録、空の移行元は使えない。

新 PC で、取り込み先の親（`~/.omp/agent/` または `~/environment/`）を用意する。初回の会話を始める前に行う。
既に記録がある場合は混ぜない。必要なら既存のディレクトリを本人が別名で保管する。
旧 PC で控えた SHA-256 と一致しなければ取り込まない。

```bash
sha256sum /mnt/transfer/sessions.tar
dotfiles-migrate import sessions /mnt/transfer/sessions.tar
dotfiles-migrate import sessions /mnt/transfer/sessions.tar --apply
```

`--apply` なしでは書き込まず、取り込み時には一覧と各ファイルの SHA-256 を照合する。実行時も照合し、成功してから未作成または空の取り込み先に置く。失敗したら元の内容と媒体を確認し、途中までの tar を使い回さない。
旧 PC と同じ作業パスで OMP から既知の会話を開き、新しい会話も保存できることを確かめる。資料は本文と参照している図を開く。

### Hindsight の記憶

`dotfiles-migrate` は Docker やサービスを操作しない。Hindsight を使う PC 同士で、**停止している PostgreSQL のデータだけ**を次の手順で移す。
送受信側の CPU アーキテクチャ、[Hindsight のイメージの digest](../knowledge/module.nix)、PostgreSQL のメジャー版、コンテナ内の UID・GID をそろえる。旧 PC で既知のプロジェクトと保存済み文書を控える。
設定用の `hindsight.env` やモデルのマウント先は対象外。
ここではローカルの rootful Docker の標準 `local` ボリュームだけを扱う。他のマウント、外部テーブルスペース、別の書き込み経路がある場合は進めない。

両側で保守時間を確保し、利用者とジョブの書き込みを終える。以下は WSL の専用の Bash で、各ブロックを順に実行する。途中で失敗したら起動せずに調べる。`pg_controldata` は対象の PostgreSQL と同じメジャー版のものを用意する。
配備や再起動は復旧確認まで行わない。**停止は作業者が明示的に行う**。`docker` の停止だけでは `live-restore` でコンテナが残りうる。

```bash
set -euo pipefail
umask 077
media=/mnt/transfer
unit=docker-hindsight.service
pgctl=$(command -v pg_controldata)
d() { docker --host unix:///var/run/docker.sock "$@"; }
offline() {
  state=$(systemctl show "$unit" -p ActiveState --value)
  test "$state" = inactive
  running=$(d ps -q --filter volume=hindsight-data)
  test -z "$running"
}
check_db() {
  bad=$(sudo find "$1" \( ! -type d ! -type f -o -type f -links +1 -o -name postmaster.pid \) -print -quit)
  test -z "$bad"
  control=$(sudo find "$1" -type f -path '*/global/pg_control' -print)
  test -n "$control"
  test "$(printf '%s\n' "$control" | wc -l)" -eq 1
  db=${control%/global/pg_control}
  sudo test -s "$db/PG_VERSION"
  sudo stat -c '%u:%g %a %n' "$1" "$db" "$control"
  sudo env LC_ALL=C "$pgctl" "$db" | grep -E '^Database cluster state: +shut down$'
}
sudo systemctl stop "$unit"
offline
```

新 PC で `docker volume ls` 相当の `d volume ls` が成功し、`hindsight-data` がまだなければ、ここでだけ `d volume create hindsight-data` を実行する。旧 PC にない場合は中止する。両側で次を実行し、実際の保存先を確認する。

```bash
test "$(d volume inspect -f '{{.Driver}}' hindsight-data)" = local
test "$(d volume inspect -f '{{if .Options}}custom{{else}}default{{end}}' hindsight-data)" = default
vol=$(d volume inspect -f '{{.Mountpoint}}' hindsight-data)
test "$vol" = /var/lib/docker/volumes/hindsight-data/_data
test "$(sudo realpath -e "$vol")" = "$vol"
sudo stat -c '%u:%g %a %n' "$vol"
```

旧 PC では停止状態と DB の正常終了を確認する。GNU tar で所有者を数値のまま保存し、停止中の元と照合する。表示された所有者・モードと SHA-256 は媒体とは別に控える。

```bash
check_db "$vol"
offline
set -C
sudo tar --numeric-owner -C "$vol" -cf - . > "$media/hindsight.tar"
sudo tar --numeric-owner -C "$vol" -df - < "$media/hindsight.tar"
offline
sha256sum "$media/hindsight.tar"
```

新 PC では、まず `sha256sum /mnt/transfer/hindsight.tar` の値を旧 PC の控えと照合する。一致を確認した自分のアーカイブだけを使う。
ボリューム内に直接展開せず、同じファイルシステム上の新しい場所に復元する。

```bash
offline
stage=$(sudo mktemp -d /var/lib/hindsight-restore.XXXXXXXX)
printf '退避先: %s\n' "$stage"
test "$(sudo stat -c %d "$stage")" = "$(sudo stat -c %d "$vol")"
sudo mkdir "$stage/restored"
sudo tar --numeric-owner --same-owner --same-permissions -C "$stage/restored" -xf - < "$media/hindsight.tar"
sudo tar --numeric-owner -C "$stage/restored" -df - < "$media/hindsight.tar"
check_db "$stage/restored"
sudo ls -la "$vol"
```

旧 PC の所有者・モードと一致し、既存の内容をそのまま退避してよいと判断したら、以下を実行する。初回起動で初期化済みのボリュームでも、中身を削除したり混ぜたりしない。`$stage` の場所を控える。

```bash
offline
sudo mv --no-copy -T "$vol" "$stage/before"
sudo mv --no-copy -T "$stage/restored" "$vol"
offline
sudo tar --numeric-owner -C "$vol" -df - < "$media/hindsight.tar"
check_db "$vol"
```

起動前に切り替えを取り消すときは、停止を再確認する。復元分が既に `$vol` にあれば `sudo mv --no-copy -T "$vol" "$stage/rejected"` で残し、`$vol` が存在しないことを確認して `sudo mv --no-copy -T "$stage/before" "$vol"` で戻す。
照合がすべて成功した場合だけ、新 PC で `sudo systemctl start "$unit"`、`systemctl is-active "$unit"`、`curl -fsS http://127.0.0.1:3111/health` を順に実行する。
既知の文書を同じプロジェクトで取得できることまで確かめる。起動後に書き込みがあれば、退避分へ機械的に戻さない。

### ノート

[Windows の準備](windows.md)に従い、既存の同期とバックアップのタスクを無効にしてから、`~/environment/obsidian-scripts` で復元元を一つだけ選ぶ。
restic なら `bash notes prepare restic --what-if` で予定を確認してから `bash notes prepare restic` を実行する。
Drive からなら `restic` を `drive`、復元済みの保管庫なら `existing` に替える。既知のノートとバックアップを読めることを確かめる。同期の有効化は別の判断とし、移行時に `activate` を実行しない。

## Distributionのbackup

稼働中のDBをfileごとにコピーせず、書込みを止めたdistribution全体をWSLの標準exportで保存する。
全sessionの作業とserviceの書込みが終わったことを確認してから、Windows PowerShellで実行する。
ここでの停止は同じdistributionの全processを止めるため、検証中のsessionから実行しない。

```powershell
wsl.exe --list --verbose
wsl.exe --terminate 'NixOS'
wsl.exe --export 'NixOS' 'E:\EncryptedBackup\NixOS.tar'
Get-FileHash -Algorithm SHA256 'E:\EncryptedBackup\NixOS.tar'
```

`NixOS`はhostの`dotfiles.workstation.wsl.distroName`へ、保存先は暗号化された外部媒体の実際のpathへ置き換える。
export前に書込みを止められなかったbackupは、DBの整合性を保証したbackupとして扱わない。
Windowsの`.wslconfig`と追加drive上のdataはexportに含まれないため、別に保存する。

## 別名でのrestore

元のdistributionを削除せず、新しい名前と空の保存directoryへimportする。
復旧確認前に`wsl.exe --unregister`を使わない。
別名のdistributionもWSL2のkernelを共有するため、既存環境との資源やnetworkの分離は保証されない。
既存のdotfiles環境が稼働中の場合は、zramとcontainer networkへ干渉しないことを起動前に確認し、分離できなければ別PCか独立したVMでrestoreを検証する。

```powershell
wsl.exe --import 'NixOS-Restore' 'D:\WSL\NixOS-Restore' 'E:\EncryptedBackup\NixOS.tar' --version 2
wsl.exe --distribution 'NixOS-Restore' --user nixos
```

restoreしたdistributionを同一hostの復旧環境として使う場合も、元の環境と同時に外部送信するtimerやAgent sessionを動かさない。
継続運用する登録名はhost profileへ反映し、通常の検証、commit、rebuildを通す。
別hostとして使う場合は、持ち込んだhost identityと認証をそのまま再利用せず、[SOPS登録](sops-enrollment.md)と再認証を行う。

restoreの成功は、importの終了statusだけでは判定しない。
復旧対象の既知のdataを読み、採用clientを起動し、`dotfiles-doctor`のfailureを解消し、Windows相互操作を実際に確認する。
復旧環境で書込みと再起動を行った後も同じdataが読めることを確認してから、backupを復旧可能と記録する。
検証をしていないbackupと、空のDBで起動できただけの環境は、restore済みとして扱わない。
