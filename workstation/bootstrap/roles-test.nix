{
  lib,
  pkgs,
  nixosConfigurations,
}:

let
  inherit (nixosConfigurations)
    nixos
    personal
    public
    tcs-a295
    ;
  backupKey = "notes/restic_password";
  signingKeys = map (name: "tcs-ocr-release/${name}") [
    "nix-signing-key"
    "cosign-signing-key"
    "cosign-signing-key-password"
  ];
  holdsSigningKeys = cfg: lib.all (key: cfg.sops.secrets ? ${key}) signingKeys;
  lacksSigningKeys = cfg: !(lib.any (key: cfg.sops.secrets ? ${key}) signingKeys);
  tasks = [
    "dotfiles-agent-journal"
    "dotfiles-agent-memory-harvest"
    "dotfiles-check-contract-generator-registry"
  ];
  scheduled =
    cfg:
    builtins.attrNames cfg.home-manager.users.${cfg.dotfiles.workstation.username}.systemd.user.timers;
  portable =
    cfg:
    !(cfg.sops.secrets ? ${backupKey})
    && lacksSigningKeys cfg
    && !(cfg.environment.etc ? "dotfiles/notes.json")
    && !(cfg.fileSystems ? "/mnt/g")
    && lib.intersectLists tasks (scheduled cfg) == [ ];

  # 同じ C: 一台の配置で、担当しない処理の保存先と鍵が渡らないことを確かめる。
  laptop =
    sync: backup:
    (personal.extendModules {
      modules = [
        {
          dotfiles.workstation.wsl.notes = {
            enable = true;
            inherit sync backup;
            paths = {
              notes = "C:\\My Notes";
              tools = "C:\\Tools";
              drive = "C:\\クラウド\\Vault";
              repository = "C:\\Backup";
            };
          };
        }
      ];
    }).config;
  syncOnly = laptop true false;
  backupOnly = laptop false true;
  localOnly = laptop false false;
  layout = cfg: cfg.environment.etc."dotfiles/notes.json".source;
in
assert lib.all (host: portable host.config) [
  public
  personal
  tcs-a295
];
assert lib.all (task: builtins.elem task (scheduled nixos.config)) tasks;
assert nixos.config.sops.secrets ? ${backupKey} && holdsSigningKeys nixos.config;
assert lib.all (cfg: !(cfg.sops.secrets ? ${backupKey})) [
  syncOnly
  localOnly
];
assert backupOnly.sops.secrets ? ${backupKey} && lacksSigningKeys backupOnly;
pkgs.runCommandLocal "check-host-roles" { nativeBuildInputs = [ pkgs.jq ]; } ''
  set -euo pipefail
  jq -e '.notes == "C:\\My Notes" and .tools == "C:\\Tools" and .drive == "C:\\クラウド\\Vault" and .repository == null' ${layout syncOnly}
  jq -e '.drive == null and .repository == "C:\\Backup"' ${layout backupOnly}
  jq -e '.drive == null and .repository == null' ${layout localOnly}
  jq -e '.drive != null and .repository != null' ${layout nixos.config}
  touch "$out"
''
