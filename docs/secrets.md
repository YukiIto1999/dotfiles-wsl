# Secrets

この手順は `account` と `personal` 用。`public` では SOPS の復号、個人の Git 設定、GitHub アカウント、Hindsight、OMP の個人用初期設定を配備しない。

暗号化済み secret の正本は `secrets/sops/assets/secrets.json`、復号に使う host key は `/var/lib/sops-nix/key.txt` である。

**配備先の限定と復号権限は異なる。** ノートのバックアップ用パスワードとリリース署名鍵を `/run/secrets/` に置くのは、その役割を選んだ機体だけ。暗号文は一つなので、登録された機体の鍵を使える管理者は全体を復号できる。設定を無効にしても鍵の失効や Windows に保存済みのパスワードの削除にはならない。
secret の取得方法は各 consumer の module が所有し、平文 file を配備するものは `sops.secrets`、要求時に復号するものは native credential command を宣言する。

## 編集

通常の編集では、checkout の root で host key を明示して SOPS を起動する。

```bash
sudo SOPS_AGE_KEY_FILE=/var/lib/sops-nix/key.txt \
  sops --config secrets/sops/assets/.sops.yaml secrets/sops/assets/secrets.json
git diff --check -- secrets/sops/assets/secrets.json
git diff -- secrets/sops/assets/secrets.json
```

平文を別ファイル、shell history、Git patch、ログへ書かない。通常の値変更で `sops updatekeys` は要らない。recipient と host key を変える手順は [SOPS の鍵](sops-enrollment.md)にある。

secret を追加するときは、先に値を消費する module に取得方法を宣言し、同じ key path を SOPS で追加する。
平文 file を配備する場合は `sops.secrets` と必要な template または file owner を宣言し、consumer を確認してから commit と `dotfiles-rebuild` を行う。
OMP は [`agents/omp/module.nix`](../agents/omp/module.nix) が宣言する native command で `typesafe/api_key`、`keenable/api_key`、`exa/api_key`、`gemini/api_key` を必要に応じて個別に復号する。
`gemini/api_key` は OMP の標準 provider `google` が使う Gemini API の有料キーで、Google AI プランの月次の API クレジットを充当する。Antigravity のログインは OMP に入れない（[道具の使い方](tools.md#antigravity-cliagy)）。
Web 検索を切り替える前に、SOPS の編集でトップレベルの `keenable` と `exa` にそれぞれ `api_key` を設定する。
キーはチャットやコマンド引数に貼らず、`models.yml` や OMP の認証 DB にも複製しない。
`context-dev-scrape` は、トップレベルの `contextdev` に `api_key` を設定して rebuild したhostでだけ key を読める。
[`toolchain/module.nix`](../toolchain/module.nix) が key file を主 user 所有の mode `0400` で `/run/secrets/contextdev/api_key` へ配備し、command の curl がその file を直接読む。
未登録の host は rebuild でき、command は未登録を示して終了する。
`tcs-ocr-release` の下には、tcs-ocr-beta の release が使う秘密を三つ置く。

| 名前 | 中身 | 用途 |
|---|---|---|
| `nix-signing-key` | `nix key generate-secret` の秘密鍵 | nix store の path への署名 |
| `cosign-signing-key` | `cosign generate-key-pair` の暗号化した秘密鍵 | desktop の配布物と、その来歴・SBOM への署名 |
| `cosign-signing-key-password` | 上の鍵のパスワード | `cosign-signing-key` の復号 |

`dotfiles.toolchain.tcsOcrReleaseSigning = true` の機体だけに、主ユーザー所有のモード `0400` で `/run/secrets/tcs-ocr-release/` の同じ名前へ配備し、tcs-ocr-beta の `deploy/provenance/release.sh` が読む。
対になる公開鍵は tcs-ocr-beta の `deploy/provenance/nix-signing-key.pub` と `deploy/provenance/cosign-signing-key.pub` に固定してある。鍵を替えるときは新しい名前（`tcs-ocr-release-2` など）で作り、公開鍵の file を同じ commit で替える。

GitHub の MCP server は、OMP が起動するたびに [`agents/mcp/module.nix`](../agents/mcp/module.nix) の wrapper が account の token file を読む。token を変えた後は、OMP が server を止めてから（5分の idle か `/mcp reload`）新しい値で起動し直す。

## Identity

既定の Git の身元を SOPS から配備し、生成した Git 設定から読み込む。`dotfiles.toolchain.git.scopedIdentities` の各名前（機体ごとに宣言。例 `work`、`arg`）は、SOPS の `identity/<名前>/name` と `identity/<名前>/email` を `~/.config/git/<名前>-identity.conf` へ配備し、列挙した Git ディレクトリにだけ適用する。

identity の値は `identity/module.nix` の SOPS template を介して配備する。同 module は `secrets/sops/impl/user-secret-file.nix` を明示的に import し、user 所有と mode `0600` を一つの helper から設定する。生成後の Git 設定を直接編集せず、暗号化済み secret を編集して rebuild する。

## GitHub account

GitHub account の roster は暗号化済み store が持つ。sops は値だけを暗号化して key の構造を平文で残すので、`accounts` 配下の key が登録済み account の正本であり、`identity/module.nix` はそこから roster を導出する。宣言側に account ID を書かない。`gh` の active user と既定 token になる account は、その entry に `primary` の key を置いて印を付ける。username は `gh` の設定が消費し、token は `gh`、account ごとの GitHub MCP target、Git の credential helper が消費する。

account の追加と削除は store の編集だけで完結する。`accounts` へ entry を足し、`username` と `token` を入れ、`primary` はどれか一つの entry にだけ置く。module も profile も変えない。登録済み account を確かめるには `gh auth status` を使い、`gh auth login` と `gh auth switch` は使わない。token は最小権限にし、平文を module や生成設定へ書かない。

HTTPS の Git は、`github.com` の repository に `gh` の helper が返す primary の token を使う。primary 以外の account でしか読めない owner の repository には、担当する account の entry に `owners` の key を置き、その下に owner 名の key を置いて印を付ける。値は読まず、`primary` と同じく key の有無だけが意味を持つ。

```bash
sudo SOPS_AGE_KEY_FILE=/var/lib/sops-nix/key.txt \
  sops --config secrets/sops/assets/.sops.yaml set secrets/sops/assets/secrets.json \
  '["accounts"]["<account-id>"]["owners"]["<owner>"]' '"true"'
```

`identity/module.nix` は印から account ごとの owner を導出し、`toolchain/git/module.nix` は `https://github.com/<owner>` の credential helper を、その account の token file を読む helper へ置き換える。同じ owner を二つの account に置く構成と、primary に印を置く構成は評価時に拒否する。Git は URL の path を大文字と小文字を区別して照合するため、remote URL の owner は印と同じ表記で書く。remote URL に token を埋め込まない。

## Hindsight

HindsightのLLM provider用credentialは[`knowledge/module.nix`](../knowledge/module.nix)が宣言する`hindsight.env` templateからenvironment fileへ配備する。templateはroot所有のmode `0400`で、更新時に`docker-hindsight.service`を再起動する。既存の`opencode/go_api_key`をcredentialとして使い、endpoint、model、named volume、local model mountはsecret inventoryへ入れず、設定変更はconsumer moduleで行う。
保存時の抽出に CommandCode GOAT を予備経路として有効にするには、同じ暗号化済み store に `commandcode/api_key` を追加する。
Hindsight は OMP の認証 DB を読まないため、OMP で CommandCode に接続済みでも、SOPS に未登録なら Hindsight の予備経路は有効にならない。

HindsightのAPIは`127.0.0.1:3111`である。OMPのhookと記憶のMCP serverはcredentialを所有せず、`dotfiles-memory`を経由してAPIへ接続する。credentialの値をclient設定、Nix source、ログへ書かない。

retain入力は設定した外部LLMへ送られる。明示的な保存と記憶の収穫の入力はSOPS secretへ追加するものではなく、indicator filteringもsecretやPIIを完全には検出しない。

## ノートのバックアップ

Windows のノートを保存する restic のパスワードは、Windows 側では DPAPI で暗号化してあり、その Windows ユーザーでしか復号できない。Windows を入れ直したときにもバックアップを開けるよう、同じ値を `notes/restic_password` に置く。
`dotfiles.workstation.wsl.notes.backup = true` の機体でだけ、主ユーザー所有の `/run/secrets/notes/restic_password` に配備する。WSL からバックアップ先を読める場合は、ロックを書かずに世代を調べられる。

```bash
repo=$(jq -er '.repository // empty' /etc/dotfiles/notes.json) &&
  path=$(wslpath -u "$repo") &&
  nix shell nixpkgs#restic -c restic -r "$path" \
    --password-file /run/secrets/notes/restic_password --no-lock snapshots
```

Windows 側でパスワードを変えたときは、同じ値をこの key へ入れ直す。

OCI image digest は secret ではないため、暗号化済みファイルへ移さない。

入口は [README](../README.md)、初回の host key 登録は[運用](operations.md#新しいpcへの導入)を参照する。
