{
  lib,
  git,
  python3,
  writeShellApplication,
  writeText,
  nixosConfigurations,
}:

let
  # 初回の Git にはまだ本人の資格情報がない。起動後にだけ使うリポジトリは分けておく。
  plan =
    _: host:
    let
      cfg = host.config.dotfiles;
      ws = cfg.workstation;
      personal = ws.profile == "personal";
      github = name: "https://github.com/YukiIto1999/${name}.git";
    in
    {
      inherit (ws) homeDir dotfilesDir profile;
      inherit (ws.wsl) distroName;
      public = {
        ${ws.dotfilesDir} = github "dotfiles-wsl";
        ${ws.standardDir} = github "architecture-standard";
      };
      afterLogin =
        lib.optionalAttrs (personal || cfg.knowledge.journal.enable) {
          "${ws.environmentDir}/agent-journal" = github "agent-journal";
        }
        // lib.optionalAttrs personal {
          "${ws.environmentDir}/obsidian-scripts" = github "obsidian-scripts";
        }
        // lib.mapAttrs' (
          _: check: lib.nameValuePair check.directory check.repository
        ) cfg.toolchain.projectChecks;
    };
  plans = writeText "dotfiles-hosts.json" (builtins.toJSON (lib.mapAttrs plan nixosConfigurations));
in
writeShellApplication {
  name = "dotfiles-bootstrap";
  runtimeInputs = [ git ];
  passthru = { inherit plans; };
  text = ''
    exec ${python3}/bin/python3 -EsB ${./.}/bootstrap.py ${plans} "$@"
  '';
}
