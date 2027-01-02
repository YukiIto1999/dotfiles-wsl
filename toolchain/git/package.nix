/**
  全repositoryへ配るGit hookの構築
  lib: 実行fileと引数を解決するNixpkgs library
  pkgs: hookの実行入口を生成する固定済みpackage集合
  戻り値: hook名をkeyとする実行package集合
*/
{
  lib,
  pkgs,
}:

let
  # repository が `.githooks/` に置いて使う githooks(5) の client 側 hook 名
  # ref と index の更新ごとにそれぞれ起動する reference-transaction と post-index-change
  # 置くだけで全 repository の git 操作に process の起動が加わるため両 hook は配布対象外
  hookNames = [
    "applypatch-msg"
    "commit-msg"
    "post-applypatch"
    "post-checkout"
    "post-commit"
    "post-merge"
    "post-rewrite"
    "pre-applypatch"
    "pre-auto-gc"
    "pre-commit"
    "pre-merge-commit"
    "pre-push"
    "pre-rebase"
    "prepare-commit-msg"
  ];

  # git を呼んだ process の PATH で動く hook
  # systemd service など bash のない呼び出し元でも同じ検査を通すために interpreter と使用する command を hook 自身に固定
  mkScript =
    name: text:
    pkgs.writeShellApplication {
      inherit name text;
      runtimeInputs = [
        pkgs.coreutils
        pkgs.git
        pkgs.gnugrep
      ];
    };

  # dotfiles が全 repository に課す検査
  # ここにない hook では repository 側の検査だけを実行
  globalChecks = {
    pre-commit = mkScript "git-global-pre-commit" (builtins.readFile ./assets/hooks/pre-commit);
    commit-msg = mkScript "git-global-commit-msg" (builtins.readFile ./assets/hooks/commit-msg);
  };

  dispatcher =
    name:
    mkScript name (
      builtins.replaceStrings
        [ "@hook@" "@globalCheck@" ]
        [
          name
          (lib.optionalString (globalChecks ? ${name}) (lib.getExe globalChecks.${name}))
        ]
        (builtins.readFile ./assets/hooks/dispatch)
    );
in
lib.genAttrs hookNames dispatcher
