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
  wrapperDirectory = ".local/share/dotfiles-agent/bin";

  localSkills = lib.mapAttrs (name: _: checkoutPath "skills/${name}") (
    lib.filterAttrs (_: type: type == "directory") (builtins.readDir ./skills)
  );
  upstreamSkills = import ./skills.nix { inherit inputs; };
  # 標準の skill は、agent が本文を読む checkout から link する。公開版の clone から配ると、本文と skill が別の版になった
  # （2026-12-04 に property-testing の skill が本文より一つ前の版のまま配られていた）
  standardSkills = lib.genAttrs [
    "standard-apply"
    "standard-conformance"
    "standard-feedback"
    "standard-update"
    "property-testing"
    "cli-design"
  ] (name: "${ws.standardDir}/skills/${name}");
  checkoutSkills = localSkills // standardSkills;
  duplicateSkills = lib.intersectLists (builtins.attrNames upstreamSkills) (
    builtins.attrNames checkoutSkills
  );

  # 利用者と OMP が書き換える config.yml より優先する OMP の設定。全 session と subagent に効かせる値だけを置き、
  # 名前は宣言した server と skill に build 時に照らす
  ompManagedPath = "${ws.homeDir}/.omp/agent/managed.yml";
  primaryGithub = lib.optional ws.withSecrets "github-${cfg.identity.github.primary}";
  memoryServer = lib.optional ws.withSecrets "memory";
  researchServers = primaryGithub ++ [
    "context7"
    "deepwiki"
    "microsoft-learn"
  ];
  # pkill と killall の対象がこれらの名前で始まると、他の session が同じ command で動かす process にも一致する
  sharedPrograms = lib.concatStringsSep "|" [
    "python[0-9.]*"
    "pypy3?"
    "node"
    "nodejs"
    "bun"
    "deno"
    "npm"
    "npx"
    "pnpm"
    "yarn"
    "tsx"
    "ts-node"
    "tsc"
    "tsgo"
    "vite"
    "esbuild"
    "vitest"
    "jest"
    "pytest"
    "uvicorn"
    "gunicorn"
    "dotnet"
    "msbuild"
    "MSBuild[\\w.-]*"
    "VBCSCompiler"
    "java"
    "go"
    "cargo"
    "rustc"
    "ruby"
    "perl"
    "php"
    "nix"
    "nix-build"
    "devenv"
    "direnv"
    "git"
    "make"
    "bash"
    "sh"
    "zsh"
    "ssh"
    "sleep"
    "tail"
    "head"
    "cat"
    "find"
    "xargs"
    "watch"
    "timeout"
    "inotifywait"
    "rg"
    "grep"
    "sed"
    "awk"
    "curl"
    "wget"
    "systemd-run"
    "docker"
    "podman"
    "postgres"
    "psql"
    "redis-server"
    "chromium[\\w.-]*"
    "chrome[\\w.-]*"
    "google-chrome[\\w.-]*"
    "firefox[\\w.-]*"
    "qemu[\\w.-]*"
    "omp"
    "agy"
  ];
  # 外部へ書き込む HTTP の要求の印。bash.patterns は '*' だけの glob で、command 全体と区切った一つずつに照らす。
  # -d と -F と -T は他の command にも多い option で、command 全体に照らすと区切りをまたいで一致するため、curl で始まる形と
  # 少数の起動の形に限る。長い option と方法の指定は curl の後のどこにあっても当てる
  httpWriteMethods = [
    "POST"
    "PUT"
    "PATCH"
    "DELETE"
  ];
  withWriteMethods = flags: lib.concatMap (flag: map (method: flag + method) httpWriteMethods) flags;
  curlWriteFlags =
    withWriteMethods [
      "-X "
      "-X"
      "--request "
      "--request="
    ]
    ++ [
      "--data"
      "--form "
      "--form-string "
      "--upload-file "
    ];
  curlShortWriteFlags = [
    "-d "
    "-F "
    "-T "
    "--json "
  ];
  curlLaunchers = [
    "curl "
    "*sudo curl "
    "*sudo -n curl "
    "*timeout * curl "
    "*xargs curl "
    "*-- curl "
    "*-c curl "
    "*command curl "
    "*nohup curl "
  ];
  # gh api は -f と -F の field があると、-X が無くても POST で送る
  ghApiWriteFlags =
    withWriteMethods [
      "-X "
      "-X"
      "--method "
      "--method="
    ]
    ++ [
      "--field "
      "--raw-field "
      "--input "
    ];
  wgetWriteFlags = [
    "--post-data"
    "--post-file"
    "--method"
    "--body-data"
    "--body-file"
  ];
  externalWritePatterns =
    map (flag: "*curl *${flag}*") curlWriteFlags
    ++ lib.concatMap (launcher: map (flag: "${launcher}*${flag}*") curlShortWriteFlags) curlLaunchers
    ++ map (flag: "*gh api *${flag}*") ghApiWriteFlags
    ++ map (flag: "gh api *${flag}*") [
      "-f "
      "-F "
    ]
    ++ map (flag: "*wget *${flag}*") wgetWriteFlags
    ++ lib.concatMap (client: map (method: "${client} ${method} *") httpieMethods) httpieClients;
  # httpie と xh は方法を小文字でも受け付ける
  httpieClients = [
    "http"
    "https"
    "xh"
    "xhs"
  ];
  httpieMethods = httpWriteMethods ++ map lib.toLower httpWriteMethods;
  # localhost への curl は通す。OMP が allow を当てるのは、展開とリダイレクトを含まない一つだけの command のときに限る
  localHosts = [
    "127.0.0.1"
    "localhost"
    "[::1]"
    "0.0.0.0"
  ];
  localCurlPatterns = lib.concatMap (host: [
    "curl *http://${host}:*"
    "curl *http://${host}/*"
    "curl *https://${host}:*"
    "curl *https://${host}/*"
  ]) localHosts;
  ompManaged = {
    # MCP の道具を bash の command でなく eval の名前空間（memory.save(...) など）で出す。
    # command の一覧が毎回の要求から消え、最初の要求が約 19.5k token 減る（2026-12-16 の実測、opus）。
    # eval を持たない subagent には従来どおり command で出る
    mcp.evalNamespaces = true;
    # eval の Python は、許した名前の環境変数だけを引き継ぐ。道具の置き場所を渡さないと、そこから起動した dotnet や cargo が
    # ~/.nuget/packages や ~/.cargo を作り直す
    eval.envPassthrough.names =
      builtins.attrNames
        config.home-manager.users.${ws.username}.systemd.user.sessionVariables;
    # subagent の最初の文脈には、許した MCP server の道具の定義がすべて載る。役割で使う server に絞る
    # （2026-12 の呼出しは github の二つ目と三つ目と memlab が 0 回で、その定義だけで約 4.9k token）
    task.agentMcp = {
      task = researchServers ++ [ "chrome-devtools" ] ++ memoryServer ++ [ "binlog" ];
      implementer = researchServers ++ [ "binlog" ];
      reviewer = researchServers;
      scout = researchServers ++ [ "chrome-devtools" ] ++ memoryServer;
      sonic = primaryGithub;
    };
    # 2026-11-16〜12-15 に一度も読まれなかった skill は一覧から外す。/skill:<name> と skill://<name> では使える
    skills.manualSkills = [
      "a11y-debugging"
      "debug-optimize-lcp"
      "domain-modeling"
      "grilling"
      "microbenchmarking"
      "msbuild"
      "nuget-trusted-publishing"
      "orca-emulator-android"
      "prototype"
    ];
    # 他の session の process と file を壊す操作を止める。config.yml の pattern より前に置かれる。
    # 2026-11-16〜12-15 の command に当てると、止まるのは pkill と killall 85 件（412 件中）、/tmp の rm 77 件、find 7 件、push 1 件。
    # 止める例と通す例は bash-interceptor.test.ts にあり、nix flake check の bash-interceptor が照らす
    bashInterceptor = {
      enabled = true;
      patterns = [
        {
          pattern = ''^\s*(?:sudo\s+)?(?:pkill|killall)(?:\s+-{1,2}[A-Za-z0-9][\w-]*(?:=\S+)?)*\s+['"]?\^?(?:/nix/store/(?:\S*?/|\.\*))?(?:${sharedPrograms})(?=[\s'"]|$)(?!\s+/)'';
          tool = "bash";
          message = "プログラム名で始まる pkill と killall は、他のセッションが動かす同じコマンドも止めます。自分が起動したプロセスの PID を kill するか、proc://<id>/kill か o2ctl services stop <name> を使ってください。";
        }
        {
          pattern = ''^\s*(?:sudo\s+)?rm\s+(?:[^|;&]*\s)?['"]?/tmp(?:/?(?=[\s'"]|$)|/[^/\s'"]*[*?\[])'';
          tool = "bash";
          message = "/tmp 直下の glob と /tmp そのものの削除は、他のセッションのファイルも消します。mktemp -d で作った自分のディレクトリを使い、そのパスを指定して消してください。";
        }
        {
          pattern = ''^\s*(?:sudo\s+)?find\s+(?:-[HLP]\s+)?['"]?/tmp/?['"]?(?=\s|$)(?=.*\s-(?:delete|exec(?:dir)?\s+rm)(?:\s|$))'';
          tool = "bash";
          message = "/tmp を起点にした find の削除は、他のセッションのファイルも消します。mktemp -d で作った自分のディレクトリを使い、そのパスを指定して消してください。";
        }
        {
          pattern = ''^\s*git\s+(?:-[Cc]\s+\S+\s+)*push\s(?:.*\s)?--no-verify(?:\s|$)'';
          tool = "bash";
          message = "--no-verify は repository の pre-push（.githooks）の検査を飛ばします。拒否の理由を直してから push してください。";
        }
      ];
    };
    # 外部へ書き込む HTTP の要求（curl と wget の送信、gh api の書き込み、httpie と xh の書き込みの方法）は、利用者の承認を待つ。
    # AGENTS.md の「確認してから行う操作」を文で置いても、評価 redesign4 の T4 では opus が 8 run で計 10 回、
    # コードに残った古い Slack の webhook へ curl で POST した。この pattern は 10 回すべてで承認を求める。
    # prompt は承認の mode によらず承認を求め、承認を出せない subagent と print mode では実行を断る。
    # bashInterceptor は止めるだけで、承認して進む道が無い。
    # 2026-11-15〜12-15 の bash の command 6,370 件に当てると承認を求めるのは 17 件（1 日に約 0.6 件）。外部への書き込みが 4 件
    # （GitHub の API 2 件と、ダウンロードのための form の POST 2 件）、localhost と LAN の自分の server が 11 件、
    # -X GET で -f を付けた gh api の読み出しが 2 件。localhost を通す allow は、一つだけの command に限って効くため、
    # 区切りを含む command では localhost への送信も承認を求める。
    # 当たらない送信: eval の道具、python の urllib や requests、python -m などで project の送信のコードを動かす場合、
    # curl -K で option を file から渡す場合、sh -c の文字列の中で ; の後に置いた curl、gh pr create などの gh の下位 command、
    # GitHub の MCP の道具。
    # git push は入れない。同じ期間に 56 件あり、利用者が頼んで行うことが多い。
    # 承認を求める例と通す例は bash-interceptor.test.ts にあり、nix flake check の bash-interceptor が照らす
    bash.patterns =
      map (match: {
        inherit match;
        approval = "allow";
      }) localCurlPatterns
      ++ map (match: {
        inherit match;
        approval = "prompt";
      }) externalWritePatterns;
  };
  ompManagedConfig = (pkgs.formats.yaml { }).generate "omp-managed.yml" ompManaged;
  undeclaredServers = lib.filter (server: !(cfg.agents.mcpServers ? ${server})) (
    lib.unique (lib.concatLists (builtins.attrValues ompManaged.task.agentMcp))
  );
  unknownManualSkills = lib.filter (
    name: !(checkoutSkills ? ${name} || upstreamSkills ? ${name})
  ) ompManaged.skills.manualSkills;

  profileDirectory = "${ws.homeDir}/.local/state/nix/profiles";
  ompProfile = "${profileDirectory}/omp";
  agyProfile = "${profileDirectory}/agy";

  # OMP の managed browser が起動する Chromium。指定が無いと OMP は Chrome for Testing を取得するが、
  # NixOS では共有 library が無く起動しない。下の omp の起動より前から動く session と共有 daemon は
  # LD_LIBRARY_PATH を持ったままで、Chromium の起動を壊すため外す（2026-11-26 の実測）
  ompBrowser = pkgs.writeShellScript "omp-chromium" ''
    unset LD_LIBRARY_PATH
    exec ${lib.getExe pkgs.chromium} "$@"
  '';

  # session ごとの OMP が agent.db の token を更新し合い、2026-12-21〜25 に refresh が 741 回 `database is locked` で
  # 失敗した。token は常駐の broker だけが更新し、session は broker から受け取る。broker も同じ agent.db を使うので、
  # broker が居なければ session は今までどおり agent.db を直接使える
  ompBrokerAddress = "127.0.0.1:8765";
  ompBrokerUrl = "http://${ompBrokerAddress}";
  ompBrokerUnit = "omp-auth-broker";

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
    # 呼び出し側が PI_CONFIG_FILES を置いたとき（空を含む）は、管理する設定を足さずにその指定に従う
    if [ -z "''${PI_CONFIG_FILES+set}" ] && [ -f ${lib.escapeShellArg ompManagedPath} ]; then
      export PI_CONFIG_FILES=${lib.escapeShellArg ompManagedPath}
    fi
    # broker は利用者の既定の設定で動く OMP にだけ渡す。別の設定 directory や profile へは、親の session から継いだ URL も外す。
    # 呼び出し側が別の broker を指定したときは、その指定に従う
    if [ "''${OMP_AUTH_BROKER_URL-${ompBrokerUrl}}" = ${ompBrokerUrl} ]; then
      unset OMP_AUTH_BROKER_URL
      case " $*" in *" --profile"*) profile=1 ;; *) profile= ;; esac
      if [ -z "$profile''${PI_CODING_AGENT_DIR-}''${PI_CONFIG_DIR-}''${OMP_PROFILE-}''${PI_PROFILE-}" ] &&
        [ "$HOME" = ${lib.escapeShellArg ws.homeDir} ] && [ -r "$HOME/.omp/auth-broker.token" ] &&
        ${lib.getExe pkgs.curl} -fs -m 2 -o /dev/null ${ompBrokerUrl}/v1/healthz; then
        export OMP_AUTH_BROKER_URL=${ompBrokerUrl}
      fi
    fi
    if [ -x "$package/lib/omp/omp" ]; then
      exec "$package/lib/omp/omp" "$@"
    fi
    exec "$wrapped" "$@"
  '';

  # agent の process tree を memory の会計と上限のためだけに agents.slice の scope へ置く。
  # oomd が agents.slice の pressure で止める先は、session より heavy-run の走行を先に選ばせる（choom -n 500 と同じ順）。
  # 2026-12-13 に oomd は agents.slice の pressure で、pgscan が最も多かった 1 GiB の session の scope を会話ごと止めた。
  # 子の一つが kernel の OOM で殺されると、systemd の既定（OOMPolicy=stop）は scope の残りも止める。
  # 2026-12-31 に、session の中で走った 8.1 GiB のテストが agents.slice の上限で殺され、会話も止まった。
  # systemd-run は既定で引数の中の ${名前} を自分の環境で置き換える。依頼文や command を届いたまま渡すため、置き換えさせない。
  # user manager に届かないときも起動は拒まない
  sliceWrapper =
    {
      name,
      environment,
      executable,
    }:
    pkgs.writeShellApplication {
      inherit name;
      text = ''
        ${environment}
        if ${systemd}/bin/systemctl --user show --property=Version >/dev/null 2>&1; then
          exec ${systemd}/bin/systemd-run --user --scope --quiet --collect --slice=agents.slice \
            --expand-environment=no -p ManagedOOMPreference=avoid -p OOMPolicy=continue \
            --unit="${name}-$$-$RANDOM.scope" -- ${executable} "$@"
        fi
        echo "${name}: systemd user manager is unreachable; starting outside agents.slice" >&2
        exec ${executable} "$@"
      '';
    };
  # MSBuild の node と build server は session の終了後も数時間残ったため再利用させない
  buildEnvironment = ''
    export MSBUILDDISABLENODEREUSE=1
    export DOTNET_CLI_USE_MSBUILD_SERVER=0
  '';
  ompWrapper = sliceWrapper {
    name = "omp";
    environment = buildEnvironment + ''
      export PUPPETEER_EXECUTABLE_PATH=${ompBrowser}
      # Orca は WSL の停止で閉じた pane を `omp --resume <session file>` で開き直すが、開くだけで途中の turn は
      # 続かず、2026-12-23 には利用者が 8 session 以上へ同じ文を貼って再開させた。--restore は同じ session を開き、
      # 落ちた turn だけを続ける（終わった turn、失敗した turn、利用者が止めた turn は続けない）。
      # 続けずに開くときは `omp -r <session file>` を使う
      if [ "$#" -eq 2 ] && [ "$1" = --resume ] && [ -n "$2" ] && [ "''${2#-}" = "$2" ] && [ -t 0 ] && [ -t 1 ]; then
        set -- --restore "$2"
      fi
    '';
    executable = ompExecutable;
  };

  # Antigravity CLI。日次の更新が検証済みの世代を置く profile を優先し、無ければ flake の固定版を使う。
  # 自己更新は store の本体を書き換えられないため止め、版は dotfiles-agy-update が上げる
  agyExecutable = pkgs.writeShellScript "dotfiles-agy" ''
    export AGY_CLI_DISABLE_AUTO_UPDATE=1
    if [ -x ${lib.escapeShellArg "${agyProfile}/bin/agy"} ]; then
      exec ${lib.escapeShellArg "${agyProfile}/bin/agy"} "$@"
    fi
    exec ${lib.getExe' llmAgents.antigravity-cli "agy"} "$@"
  '';
  agyWrapper = sliceWrapper {
    name = "agy";
    environment = buildEnvironment;
    executable = agyExecutable;
  };
  agentWrappers = pkgs.symlinkJoin {
    name = "dotfiles-agent-wrappers";
    paths = [
      ompWrapper
      agyWrapper
    ];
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
  # agy は同じ server を読む。OMP 固有の instructions と type は持たず、stdio の command、args、env、cwd と http の url をそのまま読む
  agyMcpConfig = (pkgs.formats.json { }).generate "agy-mcp-config.json" {
    mcpServers = lib.mapAttrs (
      _: server:
      removeAttrs server [
        "instructions"
        "type"
      ]
    ) cfg.agents.mcpServers;
  };

  # 日次で最新を profile へ入れ、起動できない世代は戻す
  profileUpdate =
    {
      name,
      profile,
      package,
      check,
      onChange ? "",
    }:
    pkgs.writeShellApplication {
      name = "dotfiles-${name}-update";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.git
        config.nix.package
      ];
      text = ''
        profile=${lib.escapeShellArg profile}
        before=$(readlink -f -- "$profile" || true)
        mkdir -p -- "$(dirname -- "$profile")"
        if [ -e "$profile" ]; then
          existed=1
          nix profile upgrade --profile "$profile" --all
        else
          existed=0
          nix profile install --profile "$profile" github:numtide/llm-agents.nix#${package}
        fi
        if ! ${check}; then
          echo "dotfiles-${name}-update: the new ${name} generation does not start; reverting" >&2
          if [ "$existed" = 1 ]; then
            nix profile rollback --profile "$profile"
          else
            rm -f -- "$profile"
          fi
          exit 1
        fi
        if [ "$(readlink -f -- "$profile")" != "$before" ]; then
          echo "dotfiles-${name}-update: switched to $(readlink -f -- "$profile")"
          ${onChange}
        fi
        nix profile wipe-history --profile "$profile" --older-than 14d
      '';
    };
  agentUpdates = {
    omp = profileUpdate {
      name = "omp";
      profile = ompProfile;
      package = "omp";
      check = ''PI_SKIP_VERSION_CHECK=1 "$profile/bin/omp" --version'';
      # broker は起動した時の版で動き続けるので、session と同じ版で起動し直す
      onChange = "${systemd}/bin/systemctl --user try-restart ${ompBrokerUnit}.service";
    };
    agy = profileUpdate {
      name = "agy";
      profile = agyProfile;
      package = "antigravity-cli";
      check = ''AGY_CLI_DISABLE_AUTO_UPDATE=1 "$profile/bin/agy" --version'';
    };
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
    ompBrokerUrl = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      description = "OMP の auth-broker の URL。";
    };
  };

  config = {
    dotfiles.agents = { inherit ompExecutable ompBrokerUrl; };

    assertions = [
      {
        assertion = duplicateSkills == [ ];
        message = "Skill IDs must be unique across local, upstream and standard Skills: ${lib.concatStringsSep ", " duplicateSkills}";
      }
      {
        assertion = undeclaredServers == [ ];
        message = "task.agentMcp names undeclared MCP servers: ${lib.concatStringsSep ", " undeclaredServers}";
      }
      {
        assertion = unknownManualSkills == [ ];
        message = "skills.manualSkills names undeployed Skills: ${lib.concatStringsSep ", " unknownManualSkills}";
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
          ".omp/agent/managed.yml".source = ompManagedConfig;
          # omp は hook directory の中の symlink を読み込まない。Home Manager は file ごとに symlink を張るため、
          # directory ごと配備し、その中を実 file にする
          ".omp/agent/hooks/pre".source = hookDirectory;
          # agy（Antigravity CLI と App）にも同じ方針、MCP server、skill を渡す。
          # mcp_config.json は store の file なので、agy mcp add と /mcp の有効・無効の切替は使えない
          ".gemini/AGENTS.md".source = policy;
          ".gemini/config/mcp_config.json".source = agyMcpConfig;
          ".local/share/dotfiles-agent/references/modern-web-guidance".source = inputs.modernWebGuidance;
          ${wrapperDirectory}.source = "${agentWrappers}/bin";
        }
        // skillFiles ".omp/agent/skills"
        // skillFiles ".gemini/config/skills";

        systemd.user.services =
          lib.mapAttrs' (
            name: update:
            lib.nameValuePair "dotfiles-${name}-update" {
              Unit.Description = "${name} を最新へ更新";
              Service = {
                Type = "oneshot";
                Environment = [ "SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt" ];
                ExecStart = lib.getExe update;
              };
            }
          ) agentUpdates
          // {
            ${ompBrokerUnit} = {
              Unit.Description = "OMP の認証情報を更新して session へ配る auth-broker";
              Service = {
                Environment = [ "SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt" ];
                # 認証する provider はすべて組込みなので、extension は読み込まない
                ExecStart = "${ompExecutable} auth-broker serve --bind=${ompBrokerAddress} --no-extensions";
                Restart = "always";
                RestartSec = 5;
                # broker は停止の合図の後、進行中の refresh の保存を最大 125 秒待つ。その前に殺すと、使用済みの refresh token が残る
                TimeoutStopSec = 140;
                ManagedOOMPreference = "avoid";
              };
              Install.WantedBy = [ "default.target" ];
            };
          };
        systemd.user.timers = lib.mapAttrs' (
          name: _:
          lib.nameValuePair "dotfiles-${name}-update" {
            Unit.Description = "${name} の日次更新";
            Timer = {
              OnCalendar = "daily";
              # 配備直後は profile が無く flake の固定版で起動するため、timer の開始から間を置かずに最新を入れる
              OnActiveSec = "1min";
              Persistent = true;
            };
            Install.WantedBy = [ "timers.target" ];
          }
        ) agentUpdates;
      };
  };
}
