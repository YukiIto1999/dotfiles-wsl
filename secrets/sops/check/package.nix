{
  age,
  lib,
  python3,
  runCommandLocal,
  sops,
}:

let
  python = python3.withPackages (ps: [ ps.pyyaml ]);
  empty = runCommandLocal "sops-check-empty" { } ''mkdir "$out"'';
  name = "dotfiles-sops-check";
  package =
    runCommandLocal name
      {
        meta.mainProgram = name;
        passthru = {
          policyTest = test "sops-policy";
          keyTest = test "bootstrap-age-key";
        };
      }
      ''
        mkdir -p "$out/bin"
        exe="$out/bin/${name}"
        echo '#!${python.interpreter} -IB' > "$exe"
        substitute ${./sops_check.py} checker \
          --replace-fail '@assets@' '${../assets}' \
          --replace-fail '@age@' '${age}' \
          --replace-fail '@sops@' '${sops}' \
          --replace-fail '@empty@' '${empty}'
        cat checker >> "$exe"
        chmod +x "$exe"
      '';
  test =
    suite:
    runCommandLocal "check-${suite}" { } ''
      ${python.interpreter} -IB ${./sops_check_test.py} ${lib.getExe package} ${suite}
      touch "$out"
    '';
in
package
