# dotfiles-wsl

WSL2 上の NixOS で、AI agent と一緒に開発するための個人用の開発機を、一つの flake で宣言する。
対象は x86_64 の NixOS-WSL で、主ユーザーの既定名は `nixos`。

## 別の PC に構築する

[Windows の準備](docs/windows.md)を済ませ、NixOS-WSL で次のどちらかを実行する。Git の事前インストールは不要。

```bash
# 公開構成。個人の鍵がなくても使える
nix --extra-experimental-features 'nix-command flakes' run github:YukiIto1999/dotfiles-wsl#bootstrap -- public

# 本人用。SOPS の鍵を登録して、起動後に日誌とノートのリポジトリも取得する
nix --extra-experimental-features 'nix-command flakes' run github:YukiIto1999/dotfiles-wsl#bootstrap -- personal
```

最初のコマンドは公開リポジトリを取得し、次の操作を表示する。既存の作業や Windows の設定は書き換えない。
[初回起動と本人確認](docs/operations.md#新しいpcへの導入)を済ませたら `dotfiles-bootstrap <機体名> --finish` で残りを取得し、全体を点検する。履歴やノート本体を引き継ぐ場合は[データの復旧](docs/recovery.md)も行う。

## 持つもの

| 場所 | 内容 |
|---|---|
| `hosts/` | 公開・本人用の構成と各機体の差分（WSL の資源、ドライブ、定時処理） |
| `workstation/bootstrap/` | 機体ごとの取得先、初回の取得、起動後の点検 |
| `workstation/` | NixOS-WSL、nix、user、locale、font、storage、memoryの保護、Docker、`dotfiles-rebuild`、`dotfiles-doctor` |
| `secrets/`、`identity/` | sops で暗号化した secret、GitHub account と Git の身元 |
| `toolchain/` | CLI、language server、Git の設定と global hook |
| `agents/` | OMP と agy（Antigravity CLI）と起動 wrapper、OMP の設定、MCP server、方針（`AGENTS.md`、`RULES.md`）、出力に応じて差し込む rule、skill |
| `knowledge/` | Hindsight（記憶）、記憶の MCP、日誌、訂正の収穫 |
| `docs/` | [設計](docs/design.md)と[運用](docs/operations.md) |

`agents/` の方針、rule、local skill は checkout への link で配備し、編集すれば次の読込から効く。
生成された設定（`~/.omp/agent/*.json`、`~/.gemini/config/mcp_config.json` など）は直接編集しない。

## よく使う操作

```bash
nix flake check --keep-going  # 変更の検査
dotfiles-rebuild              # commit 済みの HEAD を build して切り替える
dotfiles-rebuild rollback     # 直前の世代へ戻す
dotfiles-doctor               # 状態の点検と対処の案内
```

新しいPCへの導入、更新、不調の調べ方は[運用](docs/operations.md)にある。

## セキュリティ

credential を平文で commit しない。secret は `secrets/sops/assets/secrets.json` に sops で暗号化して置く。手順は [secrets](docs/secrets.md) と [SOPSの鍵](docs/sops-enrollment.md)。

## License

[MIT License](LICENSE)
