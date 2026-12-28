{
  config,
  lib,
  pkgs,
  self,
  ...
}:

let
  inherit (config.dotfiles.workstation) withSecrets;
  store = ./assets/secrets.json;
  check = self.packages.${pkgs.stdenv.hostPlatform.system}.sops-check;
  # personal は複数の新しい PC で使える。機体名のある構成では別の機体の鍵を認めない。
  host = config.networking.hostName;
  verify =
    "${check}/bin/dotfiles-sops-check --key"
    + lib.optionalString (host != "personal") " ${lib.escapeShellArg host}";
  # sops は値だけを暗号化し、key の構造は平文で残す。どの secret が登録済みかは
  # この構造が正本であり、宣言側へ写さずここから導出する
  flattenPaths =
    prefix: value:
    if builtins.isAttrs value then
      lib.concatMap (name: flattenPaths (prefix ++ [ name ]) value.${name}) (builtins.attrNames value)
    else
      [ (lib.concatStringsSep "/" prefix) ];
  storePaths = lib.sort builtins.lessThan (
    flattenPaths [ ] (builtins.removeAttrs (builtins.fromJSON (builtins.readFile store)) [ "sops" ])
  );
in
{
  options.dotfiles.secrets.paths = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    readOnly = true;
    internal = true;
    description = "暗号化済み store が持つ secret path の一覧。値は保持しない。";
  };

  config.dotfiles.secrets.paths = lib.optionals withSecrets storePaths;

  config.sops = lib.mkIf withSecrets {
    defaultSopsFile = store;
    age.keyFile = "/var/lib/sops-nix/key.txt";
    age.generateKey = false;
    age.sshKeyPaths = [ ];
    gnupg.sshKeyPaths = [ ];
  };

  # 切り替えの前に失敗させる。再起動時も、鍵を自動修正したり別の鍵で配備したりしない。
  config.system.preSwitchChecks.sops-key = lib.mkIf withSecrets verify;
  config.system.activationScripts.setupSecrets =
    lib.mkIf (withSecrets && !config.sops.useSystemdActivation)
      {
        text = lib.mkBefore ''
          ${verify} || exit 1
        '';
      };
  config.systemd.services.sops-install-secrets =
    lib.mkIf (withSecrets && config.sops.useSystemdActivation)
      {
        serviceConfig.ExecStartPre = [ verify ];
      };

  config.environment.systemPackages = [
    pkgs.sops
    pkgs.age
  ]
  ++ lib.optional withSecrets check;
}
