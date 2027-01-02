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
      # daemon.json や Docker の更新で switch が dockerd を再起動しても、project が起動した container を止めない。
      # systemd の unit が起動する Hindsight は unit の再起動で作り直される。Docker の版を一つ以上飛ばす更新では、
      # 再起動後の daemon が container とつながらないことがある
      live-restore = true;
      # 古い build cache から順に、共有されない cache と全体の上限まで BuildKit の cache を回収する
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
  # dockerd は container の作成のたびに image の中身を起動時の TMPDIR の下へ一時にマウントする。/tmp に置くと、
  # /tmp を再帰で監視する process が中を走査する間の unmount が EBUSY になり、作成が 500 で失敗してマウントも残る。
  # root だけが入れる場所に置く。停止時に消さないのは、残ったマウントの中まで削除が及ばないようにするため
  systemd.services.docker = {
    environment.TMPDIR = "/run/${temporaryMounts}";
    serviceConfig = {
      RuntimeDirectory = temporaryMounts;
      RuntimeDirectoryMode = "0700";
      RuntimeDirectoryPreserve = true;
    };
  };
  virtualisation.oci-containers.backend = "docker";
  # container の veth に IPv6 のリンクローカルアドレスを付けない。付け外しのたびに Chrome が待ち中の接続を
  # ERR_NETWORK_CHANGED で閉じ、container を使う別の作業と並んだ browser のテストが落ちる。
  # container の中と、既にある interface には効かない
  boot.kernel.sysctl."net.ipv6.conf.default.addr_gen_mode" = 1;

  # project が起動する container の上限。宣言した backend は supportSlice の側に置く。
  # MemoryHigh を置かない理由は workstation/memory/module.nix と同じ
  systemd.slices.${lib.removeSuffix ".slice" containersSlice} = {
    description = "Docker containers outside the declared backends";
    sliceConfig = {
      MemoryMax = "10%";
      MemorySwapMax = "10%";
      CPUWeight = 50;
    };
  };
}
