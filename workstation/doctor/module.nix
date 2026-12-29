{
  config,
  lib,
  pkgs,
  self,
  ...
}:

let
  cfg = config.dotfiles.workstation;
  bootstrap = self.packages.${pkgs.stdenv.hostPlatform.system}.bootstrap;
  substitutions = {
    "@dotfilesDir@" = lib.escapeShellArg cfg.dotfilesDir;
    "@hostName@" = lib.escapeShellArg config.networking.hostName;
    "@profile@" = cfg.profile;
    "@distroName@" = lib.escapeShellArg cfg.wsl.distroName;
    "@powershell@" = lib.escapeShellArg cfg.wsl.powershellCommand;
    "@windowsCheck@" = toString (pkgs.writeText "windows.ps1" (builtins.readFile ../wsl/windows.ps1));
    "@notesConfig@" = lib.escapeShellArg (
      lib.optionalString cfg.wsl.notes.enable (
        toString config.environment.etc."dotfiles/notes.json".source
      )
    );
    "@minimumFreeGiB@" = toString cfg.nix.minimumFreeGiB;
    "@python@" = lib.getExe pkgs.python3;
    "@pressure@" = "${./pressure.py}";
    "@supportSlice@" = lib.escapeShellArg cfg.memory.supportSlice;
    "@hindsightUrl@" = "http://127.0.0.1:3111";
    "@ompBrokerUrl@" = config.dotfiles.agents.ompBrokerUrl;
    "@auth@" = "${./auth.py}";
    "@standardDir@" = lib.escapeShellArg cfg.standardDir;
  };
  doctor = pkgs.writeShellApplication {
    name = "dotfiles-doctor";
    # 既定の errexit は、該当が無いと 1 を返す journalctl --grep などで check 5 以降を黙って打ち切り、
    # 2026-11-28 まで旧 cache の削除条件を含む 7 項目が表示されなかった。各 check が失敗を自分で数える
    bashOptions = [
      "nounset"
      "pipefail"
    ];
    runtimeInputs = with pkgs; [
      bootstrap
      coreutils
      curl
      findutils
      gawk
      git
      gnugrep
      procps
      systemd
    ];
    text =
      builtins.replaceStrings (builtins.attrNames substitutions) (builtins.attrValues substitutions)
        (builtins.readFile ./doctor.sh);
  };
in
{
  environment.systemPackages = [
    bootstrap
    doctor
  ];
}
