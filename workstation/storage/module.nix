{
  config,
  pkgs,
  lib,
  ...
}:

let
  cfg = config.dotfiles.workstation.storage;
  # 書き込みの量を絞る WBT を持たない WSL の kernel
  # 一度に最大 1,900 件の要求を受け取る仮想 disk
  # 溜まった書き込みの後ろに読みが並ぶのを防ぐために一度に受け取る要求数を制限
  # BFQ が読みを先に選べるように残りの要求を kernel に保持
  # 仮想 disk が回転する disk と名乗ると先読みが 8 MiB になるため SSD の既定値 128 KiB に戻す設定
  diskQueue = pkgs.callPackage ./package.nix { };
  applyDiskQueue = pkgs.writeShellScript "dotfiles-disk-queue-apply" ''
    set -euo pipefail

    ${lib.getExe' pkgs.kmod "modprobe"} bfq
    disk=$(${lib.getExe' pkgs.util-linux "findmnt"} --noheadings --raw --output SOURCE /)
    exec ${lib.getExe diskQueue} apply "/sys/class/block/''${disk##*/}"
  '';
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

  # 障害履歴を残しつつ長期稼働時の journal に明示的な上限を設定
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

  config.systemd.services.dotfiles-disk-queue = {
    description = "Let reads overtake queued writes on the WSL root disk";
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      RuntimeDirectory = "dotfiles-disk-queue";
      ExecStart = applyDiskQueue;
      # 停止時だけでなく ExecStart の失敗時にも実行されるため途中まで変更した値も復元
      ExecStopPost = "${lib.getExe diskQueue} restore";
    };
  };

  # process が走査するだけで atime が更新されるため既定の判定では期限切れにならない一時 directory
  # systemd 既定の tmp.conf を同名のファイルで置き換え
  # age-by から atime（a/A）だけを除外
  config.environment.etc."tmpfiles.d/tmp.conf".text = ''
    q /tmp 1777 root root bcmBM:10d
    q /var/tmp 1777 root root bcmBM:30d
  '';
}
