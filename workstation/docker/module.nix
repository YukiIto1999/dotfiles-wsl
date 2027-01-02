{ config, lib, ... }:

let
  cfg = config.dotfiles.workstation;
  containersSlice = "${lib.removeSuffix ".slice" cfg.memory.supportSlice}-containers.slice";
  reservedSpace = "10GB";
  unsharedMaxUsedSpace = "30GB";
  temporaryMounts = "docker-mounts";
in
{
  users.users.${cfg.username}.extraGroups = [ "docker" ];

  virtualisation.docker = {
    enable = true;
    daemon.settings = {
      # daemon.json や Docker の更新で switch が dockerd を再起動しても project が起動した container を止めない設定
      # systemd の unit が起動する Hindsight は unit の再起動時に再作成
      # Docker の版を一つ以上飛ばして更新すると再起動後の daemon が container に再接続できない可能性
      live-restore = true;
      # BuildKit の cache は古い build cache から順に回収
      # 共有されない cache と全体の使用量がそれぞれの上限に収まるまで回収
      builder.gc = {
        enabled = true;
        policy = [
          {
            keepDuration = "1440h";
            inherit reservedSpace;
            maxUsedSpace = unsharedMaxUsedSpace;
          }
          {
            inherit reservedSpace;
            maxUsedSpace = unsharedMaxUsedSpace;
          }
          {
            all = true;
            inherit reservedSpace;
            maxUsedSpace = "100GB";
          }
        ];
      };
      # docker の既定の system.slice は基盤の service と同じ上限なしの配置になるため既定のままは不可
      cgroup-parent = containersSlice;
    };
  };
  # container を作成するたびに dockerd が起動時の TMPDIR 配下に image の中身を一時マウント
  # /tmp に置くと /tmp を再帰的に監視する process の走査中に unmount が EBUSY で失敗
  # そのため作成は 500 で失敗しマウントも残存
  # 一時マウント先は root だけが入れる場所に限定
  # 残ったマウントの中まで削除が及ばないよう停止時もディレクトリを保持
  systemd.services.docker = {
    environment.TMPDIR = "/run/${temporaryMounts}";
    serviceConfig = {
      RuntimeDirectory = temporaryMounts;
      RuntimeDirectoryMode = "0700";
      RuntimeDirectoryPreserve = true;
    };
  };
  virtualisation.oci-containers.backend = "docker";
  # container の veth に IPv6 のリンクローカルアドレスを付けない設定
  # 付け外しのたびに Chrome が待機中の接続を ERR_NETWORK_CHANGED で閉じるため container を使う別の作業と並行して実行する browser のテストが失敗
  # container の中と既存の interface は適用対象外
  boot.kernel.sysctl."net.ipv6.conf.default.addr_gen_mode" = 1;

  # project が起動する container の上限
  # 宣言した backend は supportSlice 側に配置
  # workstation/memory/module.nix と同じ理由で MemoryHigh の設定を省略
  systemd.slices.${lib.removeSuffix ".slice" containersSlice} = {
    description = "Docker containers outside the declared backends";
    sliceConfig = {
      MemoryMax = "10%";
      MemorySwapMax = "10%";
      CPUWeight = 50;
    };
  };
}
