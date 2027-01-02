{
  imports = [
    ./personal.nix
    ./hardware/nixos.nix
    ./roles/contract-generator.nix
  ];

  dotfiles = {
    toolchain = {
      tcsOcrReleaseSigning = true;
      # ARG の調査と道具は IWASHI08 の repository に置き、作者も IWASHI08 にそろえる。
      git.scopedIdentities.arg = [
        "~/workspace/arg/"
        "~/projects/personal/arg-capture/"
      ];
    };
    knowledge = {
      gpuReranking = true;
      journal = {
        enable = true;
        # 既存の日誌のファイル名には Windows のコンピューター名を使っている。
        machineName = "y-itoh";
      };
      harvest.enable = true;
    };
    workstation.wsl.notes = {
      enable = true;
      sync = true;
      backup = true;
    };
  };
}
