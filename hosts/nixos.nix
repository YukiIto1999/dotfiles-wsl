{
  dotfiles = {
    toolchain.git.scopedIdentities = {
      work = [ "~/projects/business/" ];
      # ARG の調査と道具は IWASHI08 の repository に置き、作者も IWASHI08 にそろえる
      arg = [
        "~/workspace/arg/"
        "~/projects/personal/arg-capture/"
      ];
    };

    knowledge = {
      journal = {
        enable = true;
        # 既存の日誌の file 名が Windows のコンピューター名のため host ID の既定値は不可
        machineName = "y-itoh";
      };
      harvest.enable = true;
    };

    workstation = {
      wsl = {
        # WSL の DNS tunneling が応答しなくなったとき（2026-09 に nix の取得が失敗した）に公開 resolver へ切り替える
        nameservers = [
          "10.255.255.254"
          "1.1.1.1"
          "8.8.8.8"
        ];
        extraDrives = [ "G:" ];
        # processors は WSL の既定（Windows の全論理 CPU、この機体は 24）に任せる。root scheduler の vCPU は
        # Windows の通常の thread で、上限は Windows の分を確保せず WSL を 6 core 相当に止めるだけだった
        windowsConfig = {
          memoryGiB = 48;
          swapGiB = 16;
        };
      };
      storage = {
        vhd.sizeGiB = 800;
        journal.maximumGiB = 4;
      };
      nix = {
        maxJobs = 4;
        cores = 3;
        minimumFreeGiB = 32;
        targetFreeGiB = 64;
      };
      memory.user = {
        hostReservePercent = 18;
        swapMaxPercent = 70;
      };
    };
  };
}
