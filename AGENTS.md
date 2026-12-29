# dotfiles-wsl

この repository は開発機と agent の環境を宣言する。責務の置き場所は `docs/design.md` の「持つもの」、agent への指示、規則、設定の置き場所は同じ文書の「agentへの指示とskill」、変更と commit の作法は `CONTRIBUTING.md` にある。

- この開発機では最後の変更後に `heavy-run verify --memory 5 -- nix flake check --keep-going --max-jobs 1 --cores 1` を一度走らせる。他の検査の終了は待たない。Nix の Git source は未追跡のファイルを見ないので、新しいファイルは先に `git add -N` する。
- `dotfiles-rebuild` は commit 済みの HEAD を build して切り替える。未 commit の変更は配備されない。
- `agents/` の `AGENTS.md`、`RULES.md`、`rules/`、local skill は checkout への link で配備され、編集は次の session から効く。skill や rule の追加と削除、`agents/skills.nix` の変更は rebuild で link が変わる。
- agent への指示や skill を変えたら、`agent-eval` で変更前後を新しい session で比べてから採る。
- 道具の機能を狭めない。wrapper と skill は使い方を案内し、操作を止めるのは他の作業を壊す形（`agents/module.nix` の `bashInterceptor`）に限る。
- `docs/` は現在の構造と手順だけを書き、過去の実測や検討の経緯は git 管理外の `work/` に置く。
