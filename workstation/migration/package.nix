{
  lib,
  python3,
  runCommandLocal,
  writeShellApplication,
}:

let
  migrate = writeShellApplication {
    name = "dotfiles-migrate";
    text = ''
      exec ${python3}/bin/python3 -IB ${./migrate.py} "$@"
    '';
    passthru.tests = runCommandLocal "check-migration" { } ''
      ${python3}/bin/python3 -IB ${./migrate_test.py} ${lib.getExe migrate}
      touch "$out"
    '';
  };
in
migrate
