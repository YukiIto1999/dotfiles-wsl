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
  # 複数の新しい PC で使える personal
  # 機体名のある構成では別の機体の鍵は使用不可
  host = config.networking.hostName;
  verify =
    "${check}/bin/dotfiles-sops-check --key"
    + lib.optionalString (host != "personal") " ${lib.escapeShellArg host}";
  # 値だけを暗号化して key の構造を平文で残す sops
  # 登録済みの secret の一覧は宣言側に写さずこの構造を正本として導出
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

  # 鍵の検証に失敗した場合は切り替え前に処理を中止
  # 再起動時も鍵の自動修正や別の鍵での配備は不可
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
