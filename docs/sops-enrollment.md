# SOPSの鍵

**読み手:** secretを編集する運用者と、新しいホストや鍵を登録する運用者が、作業中に読む。

secretは`secrets/sops/assets/secrets.json`にageで暗号化して置き、`secrets/sops/assets/.sops.yaml`がrecipientを宣言する。
複数のホストが同じ暗号文を共有するため、併用するhost keyとrecovery keyをrecipientとして残す。

## 鍵の置き場

| 対象 | 置き場 | ownerとmode |
|---|---|---|
| host key directory | `/var/lib/sops-nix` | root:root、0700、symlink不可 |
| host key | `/var/lib/sops-nix/key.txt` | root:root、0400、symlink不可 |
| recovery key | ホスト外の外部媒体 | 運用者が保管し、登録時だけ読み取り専用で参照 |

host keyはsops-nixがactivation時に読む。
home、repository、一時directoryへ秘密鍵の複製を置かず、rootだけが読める鍵による操作はsudoを介する。
host keyはホストごとに生成し、別のホストへコピーしない。
全host keyを失った場合に備え、recovery keyをホスト外で保管する。

## secretの編集

checkoutのrootで、flakeが固定したSOPSを取得して編集する。

```sh
SOPS_PACKAGE=$(nix build --no-link --print-out-paths .#sops)
sudo env SOPS_AGE_KEY_FILE=/var/lib/sops-nix/key.txt \
  "$SOPS_PACKAGE/bin/sops" --config secrets/sops/assets/.sops.yaml \
  secrets/sops/assets/secrets.json
git diff --check
git diff -- secrets/sops/assets/secrets.json
git add -- secrets/sops/assets/secrets.json
git commit -m 'chore: 暗号化secretsの更新'
dotfiles-rebuild
```

平文を別ファイル、shell history、Git patch、ログへ書かない。
通常の値変更では`updatekeys`を使わない。
`secrets.json`を編集しただけでは`/run/secrets`に反映されず、通常のrebuildにはcommitが必要である。

## 新しいhostの登録

`public` ではこの手順は不要。本人用の構成は鍵の登録前にコミットしておく。
以下の `<host-id>` は `host-` を除いた登録名に置き換える。英小文字と数字、区切りの `-` を使う。
機体ごとに設定を持つ場合は `networking.hostName` と同じ名前にする。共通の `personal` を使う場合も、登録名は `mobile-1` など PC ごとに違う名前にする。
新しいホストのcheckoutのrootで、同じflakeのageとSOPSを取得する。

```sh
AGE_PACKAGE=$(nix --extra-experimental-features 'nix-command flakes' \
  build --no-link --print-out-paths .#age)
SOPS_PACKAGE=$(nix --extra-experimental-features 'nix-command flakes' \
  build --no-link --print-out-paths .#sops)
```

root専用のdirectory内で直接鍵を生成する。
既存の鍵やsymlinkがある場合は上書きせず止まるため、既存鍵の交換は下の復旧手順を使う。

```sh
sudo sh -c '
  set -eu
  test ! -L /var/lib/sops-nix
  install -d -m 0700 -o root -g root /var/lib/sops-nix
  test ! -e /var/lib/sops-nix/key.txt
  test ! -L /var/lib/sops-nix/key.txt
  umask 077
  "$1/bin/age-keygen" -o /var/lib/sops-nix/key.txt
  chmod 0400 /var/lib/sops-nix/key.txt
' sh "$AGE_PACKAGE"
sudo stat -c '%U:%G %a %n' /var/lib/sops-nix /var/lib/sops-nix/key.txt
sudo "$AGE_PACKAGE/bin/age-keygen" -y /var/lib/sops-nix/key.txt
```

`stat`の結果がdirectoryは`root:root 700`、鍵は`root:root 400`であることを確認する。
表示した公開鍵を`secrets/sops/assets/.sops.yaml`の`keys`に`host-<host-id>`anchorとして追加し、`creation_rules`から参照する。
秘密鍵の内容は表示しない。

読み取り専用の外部媒体からrecovery keyを参照し、暗号文のrecipientを更新する。

```sh
SOPS_AGE_KEY_FILE=/media/offline/recovery-key.txt \
  "$SOPS_PACKAGE/bin/sops" --config secrets/sops/assets/.sops.yaml \
  updatekeys secrets/sops/assets/secrets.json
```

初回の activation より前に、更新した checkout で検査コマンドをビルドする。
`personal` でも初回は登録名を指定し、別の PC の鍵を誤って使っていないことを確かめる。
Nix の `nix-command` と `flakes` がまだ無効なら、上の例と同じ `--extra-experimental-features` を `nix` の直後に加える。

```sh
p=$(nix build --no-link --print-out-paths .#sops-check)
sudo "$p/bin/dotfiles-sops-check" --key <host-id>
```

終了ステータスが `0` なら、登録名と鍵が一致し、その鍵だけで暗号文を復号して MAC を検証できた。
失敗したら activation に進まず、[検査](#検査)の対象を確認する。宣言か暗号文を直したらコマンドのビルドからやり直す。
復号が成功するまで旧recipientを外さない。
併用するhostのrecipientは、登録後も残す。

```sh
nix shell .#git -c git diff --check
nix shell .#git -c git diff -- secrets/sops/assets/.sops.yaml secrets/sops/assets/secrets.json
nix shell .#git -c git status --short
```

変更は上記の暗号化済みファイル二つだけにし、復号の確認後にrecovery keyの外部媒体を取り外す。
初回構築ではまだGit identityがないため、差分を保持して[最初の世代の作成](operations.md#新しいpcへの導入)へ進み、再ログイン後に二つのファイルを同じcommitへ記録する。
そのcommitを終えてから`dotfiles-rebuild`へ進む。
既にGit identityを配備したホストで登録する場合は、確認後に二つのファイルを同じcommitへ記録し、併用するホストへsourceを同期する。
登録操作は自動commitやdirty拒否の例外を使わない。

## 鍵を失った場合

鍵を失った新しいホストでは、profileと暗号文をcloneし、上の手順で新しいhost keyを生成する。
recovery keyで新しい公開鍵をrecipientへ追加し、新しいhost keyによる復号を確認してからbootstrapする。
失われた旧host keyのrecipientを外す場合も、先に残す鍵による復号を確認する。
漏洩した鍵を退役させる場合は、recipientを外すだけで既に取得されたsecretの平文を無効化できないため、対応するcredentialも失効させて交換する。

recovery keyも失い、復号できるhost keyも残っていない場合は、暗号文からsecretを復元できない。
SOPS鍵の再登録はsystem generationやcontainerの永続dataのrestoreではないため、それぞれのbackupを別に扱う。

## 検査

`dotfiles-sops-check` はビルド時に取り込んだ `.sops.yaml` と `secrets.json` を読む。作業中のファイルを調べるときは、上の手順でビルドし直す。
検査は鍵や権限を変更しない。終了ステータスは `0` が合格、`1` が検査失敗、`2` が引数の誤りを示す。

| コマンド | 確かめること |
|---|---|
| `dotfiles-sops-check --policy` | `recovery` 一つと各 `host-` の公開鍵を `^secrets\.json$` の規則から alias で一度ずつ参照し、暗号文の recipient と過不足なく一致する。秘密鍵は読まず、復号もしない。 |
| `sudo dotfiles-sops-check --key <host-id>` | 上記に加え、[鍵の置き場](#鍵の置き場)の所有者と権限が正しく、symlink がない。鍵は指定した `host-<host-id>` の一本だけで、その鍵で復号と MAC の検証に成功する。 |
| `sudo dotfiles-sops-check --key` | 登録名を指定せず、登録済みのいずれかの host key で同じ検査をする。recovery key は使えない。 |

本人用の構成の activation では、機体ごとの設定なら `--key` に `networking.hostName` を渡す。共通の `personal` だけは登録名を省く。
起動後は `gh auth status` でアカウントを確認する。

`nix flake check --keep-going` は実機の鍵を読まない。`sops-policy` は宣言と暗号文の照合に加え、`host-nixos` と `host-tcs-a295` が残っていることを確かめる。
`bootstrap-age-key` は一時的な鍵と暗号文で、鍵の登録、権限、復号の検査を試す。
