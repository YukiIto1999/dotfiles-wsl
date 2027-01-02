{
  imports = [
    ./personal.nix
    ./hardware/nixos.nix
    ./roles/contract-generator.nix
  ];

  dotfiles = {
    toolchain = {
      tcsOcrReleaseSigning = true;
      # ARG の調査と道具の置き場所は IWASHI08 の repository
      # 作者も IWASHI08 に統一
      git.scopedIdentities.arg = [
        "~/workspace/arg/"
        "~/projects/personal/arg-capture/"
      ];
    };
    knowledge = {
      gpuReranking = true;
      journal = {
        enable = true;
        # 既存の日誌のファイル名に使われる Windows のコンピューター名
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
