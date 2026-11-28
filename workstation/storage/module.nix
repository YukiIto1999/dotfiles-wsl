{
  config,
  pkgs,
  lib,
  ...
}:

let
  cfg = config.dotfiles.workstation.storage;
  notesResticKey = "notes/restic_password";
  notesResticEnrolled = builtins.elem notesResticKey config.dotfiles.secrets.paths;
in
{
  options.dotfiles.workstation.storage = {
    vhd = {
      sizeGiB = lib.mkOption {
        type = lib.types.ints.positive;
        default = 256;
        description = "Windows 準備で使用する root VHD 容量 GiB";
      };
      sparse = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "新規 VHD の sparse 選択 既存 VHD を変更しない宣言値";
      };
    };
    journal.maximumGiB = lib.mkOption {
      type = lib.types.ints.positive;
      default = 1;
      description = "journald 使用容量の上限 GiB";
    };
  };

  # 障害履歴を残しつつ、長期稼働時の journal に明示的な上限を設ける
  config.services.journald = {
    storage = "persistent";
    extraConfig = ''
      SystemMaxUse=${toString cfg.journal.maximumGiB}G
      MaxRetentionSec=30day
    '';
  };

  config.services.fstrim.enable = false;
  # WSL では systemd-remount-fs が省略されるため同 unit での root 再 mount は不可
  config.wsl.wslConf.boot.command = "${lib.getExe' pkgs.util-linux "mount"} -o remount,nodiscard /";

  # 一時 directory を走査するだけの process でも atime が更新され、既定の判定では期限切れにならない。
  # systemd 既定の tmp.conf を同名で置き換え、age-by から atime（a/A）だけを外す
  config.environment.etc."tmpfiles.d/tmp.conf".text = ''
    q /tmp 1777 root root bcmBM:10d
    q /var/tmp 1777 root root bcmBM:30d
  '';

  # Windows のノートの restic リポジトリ（E:\NotesBackups\restic-notes）の鍵。Windows 側の DPAPI 保存は
  # その Windows ユーザーでしか復号できないため、復元と確認は WSL からこの file で行う
  config.sops.secrets.${notesResticKey} = lib.mkIf notesResticEnrolled {
    owner = config.dotfiles.workstation.username;
  };
}
