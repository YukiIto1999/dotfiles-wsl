{
  config,
  pkgs,
  lib,
  ...
}:

let
  cfg = config.dotfiles.workstation.storage;
  # WSL の kernel は書き込みの量を絞る WBT を持たず、仮想 disk は要求を 1,900 件まで一度に受け取る。
  # 溜まった書き込みの後ろに読みが並ぶため、受け取る件数を絞って残りを kernel に置き、BFQ に読みを先に選ばせる。
  # 仮想 disk は回転する disk と名乗って先読みが 8 MiB になるため、SSD の既定の 128 KiB へ戻す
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

  config.systemd.services.dotfiles-disk-queue = {
    description = "Let reads overtake queued writes on the WSL root disk";
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      RuntimeDirectory = "dotfiles-disk-queue";
      ExecStart = applyDiskQueue;
      # 停止だけでなく ExecStart の失敗でも走るので、途中まで変えた値も戻る
      ExecStopPost = "${lib.getExe diskQueue} restore";
    };
  };

  # 一時 directory を走査するだけの process でも atime が更新され、既定の判定では期限切れにならない。
  # systemd 既定の tmp.conf を同名で置き換え、age-by から atime（a/A）だけを外す
  config.environment.etc."tmpfiles.d/tmp.conf".text = ''
    q /tmp 1777 root root bcmBM:10d
    q /var/tmp 1777 root root bcmBM:30d
  '';
}
