{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:

let
  cfg = config.dotfiles;
  ws = cfg.workstation;
  llmAgents = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system};
  systemd = config.systemd.package;

  # 本文は checkout から link し、編集を rebuild なしで反映する
  checkoutPath = relative: "${ws.dotfilesDir}/agents/${relative}";
  standardClone = "${ws.homeDir}/.local/share/dotfiles-agent/architecture-standard";
  wrapperDirectory = ".local/share/dotfiles-agent/bin";

  localSkills = lib.mapAttrs (name: _: checkoutPath "skills/${name}") (
    lib.filterAttrs (_: type: type == "directory") (builtins.readDir ./skills)
  );
  upstreamSkills = import ./skills.nix { inherit inputs; };
  # 標準は固定せず、dotfiles-standard-sync が更新する clone を指す。clone が無い間の link は宙に浮くだけで害はない
  standardSkills = lib.genAttrs [
    "standard-apply"
    "standard-audit"
    "standard-conformance"
    "standard-feedback"
    "standard-update"
    "property-testing"
  ] (name: "${standardClone}/skills/${name}");
  checkoutSkills = localSkills // standardSkills;
  duplicateSkills = lib.intersectLists (builtins.attrNames upstreamSkills) (
    builtins.attrNames checkoutSkills
  );

  ompProfile = "${ws.homeDir}/.local/state/nix/profiles/omp";

  # OMP の managed browser が起動する Chromium。指定が無いと OMP は Chrome for Testing を取得するが、
  # NixOS では共有 library が無く起動しない。下の omp の起動より前から動く session と共有 daemon は
  # LD_LIBRARY_PATH を持ったままで、Chromium の起動を壊すため外す（2026-11-26 の実測）
  ompBrowser = pkgs.writeShellScript "omp-chromium" ''
    unset LD_LIBRARY_PATH
    exec ${lib.getExe pkgs.chromium} "$@"
  '';

  # 日次の更新が検証済みの世代を置く profile を優先し、無ければ flake の固定版を使う。
  # package の bin/omp は本体の native library のために LD_LIBRARY_PATH を足し、agent が起動する command、
  # MCP server、browser にも漏らした。別の glibc で build された pulseaudio などを読み込み、Chromium や qemu が
  # `GLIBC_2.43 not found` で止まった事例が 2026-10-27〜11-26 に 7 project の 21 session であったため、
  # 本体を直接起動する。本体が必要とする library は RUNPATH で解決され、足していた pulseaudio と pipewire は
  # 音声出力（say）と Wayland の画面取得が dlopen するだけで、その二つは使わない（利用者が不要と判断）
  ompExecutable = pkgs.writeShellScript "dotfiles-omp" ''
    if [ -x ${lib.escapeShellArg "${ompProfile}/bin/omp"} ]; then
      wrapped=${lib.escapeShellArg "${ompProfile}/bin/omp"}
    else
      wrapped=${lib.getExe' llmAgents.omp "omp"}
    fi
    package=$(${lib.getExe' pkgs.coreutils "readlink"} -f -- "$wrapped")
    package=''${package%/bin/omp}
    # package の wrapper が設定していた値。版の更新は dotfiles-omp-update が行う
    export PI_SKIP_VERSION_CHECK=1
    if [ -x "$package/lib/omp/omp" ]; then
      exec "$package/lib/omp/omp" "$@"
    fi
    exec "$wrapped" "$@"
  '';

  # OMP の process tree を memory の会計と上限のためだけに agents.slice の scope へ置く。
  # user manager に届かないときも起動は拒まない
  ompWrapper = pkgs.writeShellApplication {
    name = "omp";
    text = ''
      # MSBuild の node と build server は session の終了後も数時間残ったため再利用させない
      export MSBUILDDISABLENODEREUSE=1
      export DOTNET_CLI_USE_MSBUILD_SERVER=0
      export PUPPETEER_EXECUTABLE_PATH=${ompBrowser}
      if ${systemd}/bin/systemctl --user show --property=Version >/dev/null 2>&1; then
        exec ${systemd}/bin/systemd-run --user --scope --quiet --collect --slice=agents.slice \
          --unit="omp-$$-$RANDOM.scope" -- ${ompExecutable} "$@"
      fi
      echo "omp: systemd user manager is unreachable; starting outside agents.slice" >&2
      exec ${ompExecutable} "$@"
    '';
  };

  hookDirectory = pkgs.runCommandLocal "omp-hooks-pre" { } (
    ''
      mkdir "$out"
    ''
    + lib.concatStrings (
      lib.mapAttrsToList (name: source: ''
        cp ${source} "$out"/${lib.escapeShellArg name}
      '') cfg.agents.omp.hooks
    )
  );

  mcpConfig = (pkgs.formats.json { }).generate "omp-mcp.json" {
    # server が配る instructions は全 session と subagent の prompt へ入り、Skill を入口にする経路と別の初手を指示するため載せない
    mcpServers = lib.mapAttrs (_: server: { instructions = false; } // server) cfg.agents.mcpServers;
  };

  standardSync = pkgs.writeShellApplication {
    name = "dotfiles-standard-sync";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.git
    ];
    text = ''
      clone=${lib.escapeShellArg standardClone}
      if [ ! -d "$clone/.git" ]; then
        mkdir -p -- "$(dirname -- "$clone")"
        git clone --quiet https://github.com/YukiIto1999/architecture-standard "$clone"
        exit 0
      fi
      # 既定 branch を fast-forward だけで追う。手元の変更や分岐があれば止めて知らせる
      git -C "$clone" fetch --quiet origin
      git -C "$clone" remote set-head origin --auto >/dev/null
      git -C "$clone" merge --ff-only --quiet "$(git -C "$clone" symbolic-ref --short refs/remotes/origin/HEAD)"
    '';
  };

  brief = pkgs.writeShellApplication {
    name = "dotfiles-agent-brief";
    runtimeInputs = [ pkgs.git ];
    text = ''
      exec ${lib.getExe pkgs.python3} ${./brief/work-brief.py} "$@"
    '';
  };

  dailyTimer = description: {
    Unit.Description = description;
    Timer = {
      OnCalendar = "daily";
      Persistent = true;
      RandomizedDelaySec = "30m";
    };
    Install.WantedBy = [ "timers.target" ];
  };

  # 日次で最新の omp を profile へ入れ、起動できない世代は戻す
  ompUpdate = pkgs.writeShellApplication {
    name = "dotfiles-omp-update";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.git
      config.nix.package
    ];
    text = ''
      profile=${lib.escapeShellArg ompProfile}
      mkdir -p -- "$(dirname -- "$profile")"
      if [ -e "$profile" ]; then
        existed=1
        nix profile upgrade --profile "$profile" --all
      else
        existed=0
        nix profile install --profile "$profile" github:numtide/llm-agents.nix#omp
      fi
      if ! PI_SKIP_VERSION_CHECK=1 "$profile/bin/omp" --version; then
        echo "dotfiles-omp-update: the new omp generation does not start; reverting" >&2
        if [ "$existed" = 1 ]; then
          nix profile rollback --profile "$profile"
        else
          rm -f -- "$profile"
        fi
        exit 1
      fi
      nix profile wipe-history --profile "$profile" --older-than 14d
    '';
  };
in
{
  imports = [
    ./mcp/module.nix
    ./omp/module.nix
  ];

  options.dotfiles.agents = {
    mcpServers = lib.mkOption {
      type = lib.types.attrsOf (lib.types.attrsOf lib.types.anything);
      default = { };
      description = "OMP の mcp.json の mcpServers。名前から OMP の server 定義（stdio の command と args と env と cwd、または type http と url）への対応。";
    };
    omp.hooks = lib.mkOption {
      type = lib.types.attrsOf lib.types.path;
      default = { };
      description = "~/.omp/agent/hooks/pre に置く hook。file 名から source への対応。";
    };
    ompExecutable = lib.mkOption {
      type = lib.types.path;
      readOnly = true;
      description = "scope を作らずに OMP を起動する実行ファイル。agents.slice の中で既に動く job が使う。";
    };
  };

  config = {
    dotfiles.agents.ompExecutable = ompExecutable;

    assertions = [
      {
        assertion = duplicateSkills == [ ];
        message = "Skill IDs must be unique across local, upstream and standard Skills: ${lib.concatStringsSep ", " duplicateSkills}";
      }
    ];

    home-manager.users.${ws.username} =
      { config, ... }:
      let
        link = config.lib.file.mkOutOfStoreSymlink;
        policy = link (checkoutPath "AGENTS.md");
        skillFiles =
          root:
          lib.mapAttrs' (
            name: path: lib.nameValuePair "${root}/${name}" { source = link path; }
          ) checkoutSkills
          // lib.mapAttrs' (
            name: path: lib.nameValuePair "${root}/${name}" { source = path; }
          ) upstreamSkills;
      in
      {
        home.packages = [
          brief
          standardSync
        ];
        # client の native installer や古い供給の残りが ~/.local/bin に同名の command を置くため、
        # wrapper はそれより前の専用 directory から引く（2026-11-26 の切替で ~/.local/bin/omp が旧版の 18.10.4 を起動した）
        home.sessionPath = lib.mkBefore [ "$HOME/${wrapperDirectory}" ];

        home.file = {
          ".omp/agent/AGENTS.md".source = policy;
          # omp の task subagent は AGENTS.md を継承せず、RULES.md だけを読む
          ".omp/agent/RULES.md".source = link (checkoutPath "RULES.md");
          # 出力が条件に合ったときだけ差し込む TTSR rule。directory ごと checkout へ link し、編集を rebuild なしで反映する
          ".omp/agent/rules".source = link (checkoutPath "rules");
          ".omp/agent/agents/implementer.md".source = link (checkoutPath "subagents/implementer.md");
          ".omp/agent/mcp.json".source = mcpConfig;
          # omp は hook directory の中の symlink を読み込まない。Home Manager は file ごとに symlink を張るため、
          # directory ごと配備し、その中を実 file にする
          ".omp/agent/hooks/pre".source = hookDirectory;
          ".local/share/dotfiles-agent/references/modern-web-guidance".source = inputs.modernWebGuidance;
          ${wrapperDirectory}.source = "${ompWrapper}/bin";
        }
        // skillFiles ".omp/agent/skills";

        systemd.user.services.dotfiles-standard-sync = {
          Unit.Description = "architecture-standard の clone を既定 branch へ fast-forward";
          Service = {
            Type = "oneshot";
            Environment = [ "SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt" ];
            ExecStart = lib.getExe standardSync;
          };
        };
        systemd.user.timers.dotfiles-standard-sync = dailyTimer "architecture-standard の日次同期";

        systemd.user.services.dotfiles-omp-update = {
          Unit.Description = "omp を最新へ更新";
          Service = {
            Type = "oneshot";
            Environment = [ "SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt" ];
            ExecStart = lib.getExe ompUpdate;
          };
        };
        systemd.user.timers.dotfiles-omp-update = {
          Unit.Description = "omp の日次更新";
          Timer = {
            OnCalendar = "daily";
            # 配備直後は profile が無く flake の固定版で起動するため、timer の開始から間を置かずに最新を入れる
            OnActiveSec = "1min";
            Persistent = true;
          };
          Install.WantedBy = [ "timers.target" ];
        };
      };
  };
}
