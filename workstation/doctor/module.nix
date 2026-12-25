{
  config,
  pkgs,
  ...
}:

let
  cfg = config.dotfiles.workstation;
  substitutions = {
    "@dotfilesDir@" = cfg.dotfilesDir;
    "@minimumFreeGiB@" = toString cfg.nix.minimumFreeGiB;
    "@hindsightUrl@" = "http://127.0.0.1:3111";
    "@ompBrokerUrl@" = config.dotfiles.agents.ompBrokerUrl;
    "@standardDir@" = cfg.standardDir;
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
  environment.systemPackages = [ doctor ];
}
