{
  config,
  lib,
  ...
}:

let
  cfg = config.dotfiles.workstation;
in
{
  imports = [
    ./docker/module.nix
    ./doctor/module.nix
    ./fonts/module.nix
    ./home/module.nix
    ./locale/module.nix
    ./memory/module.nix
    ./nix/module.nix
    ./rebuild/module.nix
    ./storage/module.nix
    ./user/module.nix
    ./wsl/module.nix
  ];

  options.dotfiles.workstation = {
    profile = lib.mkOption {
      type = lib.types.enum [
        "public"
        "account"
        "personal"
      ];
      default = "public";
      description = "public は公開構成、account は本人の鍵とアカウント、personal はさらに日誌とノートのリポジトリを使う。";
    };

    withSecrets = lib.mkOption {
      type = lib.types.bool;
      readOnly = true;
      internal = true;
      default = cfg.profile != "public";
    };

    username = lib.mkOption {
      type = lib.types.str;
      default = "nixos";
      description = "この host の主 user。WSL の既定 user でもある。";
    };

    homeDir = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      description = "主 user の home。username から導く。";
    };

    dotfilesDir = lib.mkOption {
      type = lib.types.str;
      default = "${cfg.environmentDir}/dotfiles-wsl";
      description = "script と設定が実行時に読む checkout の絶対パス。";
    };

    standardDir = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      # agents/AGENTS.md が本文の置き場として同じ path を名指すため、設定で skill だけを別の checkout へ向けない
      default = "${cfg.homeDir}/environment/architecture-standard";
      description = "agent が本文と skill を読む architecture-standard の checkout の絶対パス。";
    };

    environmentDir = lib.mkOption {
      type = lib.types.str;
      default = "${cfg.homeDir}/environment";
      description = "dotfiles と一緒に手入れする環境系 repository を並べる directory の絶対パス。";
    };
  };

  config.dotfiles.workstation.homeDir = "/home/${cfg.username}";
  config.assertions = [
    {
      assertion =
        cfg.withSecrets
        || (
          config.dotfiles.toolchain.git.scopedIdentities == { }
          && config.dotfiles.toolchain.projectChecks == { }
          && !config.dotfiles.knowledge.harvest.enable
          && !config.dotfiles.knowledge.journal.enable
        );
      message = "Git の身元とプロジェクト・記憶の定時処理には account または personal が必要です。";
    }
    {
      assertion = cfg.profile == "personal" || !cfg.wsl.notes;
      message = "Windows のノート連携には personal が必要です。";
    }
  ];
  config.system.stateVersion = "25.11";
}
