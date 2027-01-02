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

  # 本文を checkout から link して rebuild なしで編集を反映
  checkoutPath = relative: "${ws.dotfilesDir}/agents/${relative}";
  wrapperDirectory = ".local/share/dotfiles-agent/bin";

  localSkills = lib.mapAttrs (name: _: checkoutPath "skills/${name}") (
    lib.filterAttrs (_: type: type == "directory") (builtins.readDir ./skills)
  );
  upstreamSkills = import ./skills.nix { inherit inputs; };
  # agent が本文を読む checkout からの標準 skill の link
  # 公開版の clone から配った際に生じた本文と skill の版のずれ
  # 2026-12-04 に property-testing の skill が本文より一つ前の版のまま配られていた事例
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

  # 利用者と OMP が書き換える config.yml より優先する OMP の設定
  # 設定するのは全 session と subagent に効かせる値だけ
  # build 時に設定内の名前を宣言済みの server と skill に照合
  ompManagedPath = "${ws.homeDir}/.omp/agent/managed.yml";
  primaryGithub = lib.optional ws.withSecrets "github-${cfg.identity.github.primary}";
  memoryServer = lib.optional ws.withSecrets "memory";
  researchServers = primaryGithub ++ [
    "context7"
    "deepwiki"
    "microsoft-learn"
  ];
  # pkill と killall の対象がこれらの名前で始まると他の session が同じ command で動かす process にも一致する危険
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
  # 外部へ書き込む HTTP 要求の目印
  # '*' だけの glob を command 全体と区切った一つずつに照らす bash.patterns
  # 他の command でもよく使う option である -d と -F と -T
  # command 全体との照合で区切りをまたぐ一致を避けるため curl で始まる場合とほかの少数の起動形式に限定
  # 長い option と方法の指定は curl の後ならどの位置でも照合対象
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
  # gh api で -f や -F の field があれば -X なしでも POST で送信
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
  # httpie と xh では方法の小文字指定も可能
  httpieClients = [
    "http"
    "https"
    "xh"
    "xhs"
  ];
  httpieMethods = httpWriteMethods ++ map lib.toLower httpWriteMethods;
  # localhost への curl の許可
  # OMP の allow は command が一つだけで展開もリダイレクトもない場合に限定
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
    # MCP の道具は bash の command ではなく eval の名前空間（memory.save(...) など）で提供
    # 毎回の要求から command の一覧が消えるため最初の要求で約 19.5k token を削減（2026-12-16 に opus で実測）
    # eval を持たない subagent には従来どおり command で提供
    mcp.evalNamespaces = true;
    # 許した名前の環境変数だけを引き継ぐ eval の Python
    # 道具の置き場所を渡さないとそこから起動した dotnet や cargo が作り直す ~/.nuget/packages や ~/.cargo
    eval.envPassthrough.names =
      builtins.attrNames
        config.home-manager.users.${ws.username}.systemd.user.sessionVariables;
    # subagent の最初の文脈に許可した MCP server の道具の定義がすべて載るため役割ごとに使う server だけに限定
    # 2026-12 に github の二つ目と三つ目と memlab は呼び出し 0 回で定義だけで約 4.9k token
    task.agentMcp = {
      task = researchServers ++ [ "chrome-devtools" ] ++ memoryServer ++ [ "binlog" ];
      implementer = researchServers ++ [ "binlog" ];
      reviewer = researchServers;
      scout = researchServers ++ [ "chrome-devtools" ] ++ memoryServer;
      sonic = primaryGithub;
    };
    # 2026-11-16〜12-15 に一度も読まれなかった skill は一覧から除外
    # /skill:<name> と skill://<name> では利用可能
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
    # 他の session の process と file を壊す操作の停止
    # config.yml の pattern より前に配置
    # 2026-11-16〜12-15 の command に当てた場合の停止件数
    # pkill と killall は 412 件中 85 件
    # /tmp の rm は 77 件・find は 7 件・push は 1 件
    # bash-interceptor.test.ts にある止める例と通す例を nix flake check の bash-interceptor で検証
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
    # 外部へ書き込む HTTP 要求は利用者の承認待ち
    # 対象は curl と wget の送信・gh api の書き込み・httpie と xh の書き込み用の方法
    # AGENTS.md に「確認してから行う操作」と書いても防げなかったコードに残る古い Slack の webhook への curl での POST
    # 評価 redesign4 の T4 で opus が 8 run で計 10 回送信
    # この pattern なら 10 回すべてで承認が必要
    # prompt では承認の mode にかかわらず承認を要求
    # 承認を出せない subagent と print mode では実行を拒否
    # bashInterceptor では停止のみで承認後の続行は不可
    # 2026-11-15〜12-15 の bash の command 6,370 件に当てると承認が必要なのは 17 件（1 日に約 0.6 件）
    # 外部への書き込みは 4 件（GitHub の API 2 件とダウンロード用の form の POST 2 件）
    # localhost と LAN の自分の server への送信は 11 件
    # -X GET に -f を付けた gh api の読み出しは 2 件
    # localhost を通す allow は command が一つのときだけ有効なため区切りを含む command では localhost への送信にも承認が必要
    # pattern に一致しない送信の例
    # eval の道具や python の urllib や requests からの送信
    # python -m などで project の送信コードを動かす場合
    # curl -K で option を file から渡す場合
    # sh -c の文字列内で ; の後に置いた curl
    # gh pr create などの gh の下位 command や GitHub の MCP の道具からの送信
    # git push は同じ期間に 56 件あり利用者の依頼で行う場合が多いため対象外
    # bash-interceptor.test.ts にある承認を求める例と通す例を nix flake check の bash-interceptor で検証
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

  # OMP の managed browser が起動する Chromium
  # 指定がないと OMP が取得する Chrome for Testing は NixOS では共有 library がないため起動不可
  # 下の omp の起動前から動いている session と共有 daemon に残る LD_LIBRARY_PATH
  # Chromium の起動失敗を防ぐため LD_LIBRARY_PATH を解除（2026-11-26 に実測）
  ompBrowser = pkgs.writeShellScript "omp-chromium" ''
    unset LD_LIBRARY_PATH
    exec ${lib.getExe pkgs.chromium} "$@"
  '';

  # agent.db の token の更新は常駐の broker に限定
  # session が broker から受け取る token
  # session ごとの OMP が token 更新で競合したため 2026-12-21〜25 に `database is locked` で 741 回失敗した refresh
  # broker も同じ agent.db を使うため broker の不在時は session が従来どおり agent.db を直接利用可能
  ompBrokerAddress = "127.0.0.1:8765";
  ompBrokerUrl = "http://${ompBrokerAddress}";
  ompBrokerUnit = "omp-auth-broker";

  # 日次の更新が検証済みの世代を置く profile を優先し無いときは flake の固定版を使用
  # 本体は package の wrapper を通さずに直接起動
  # wrapper の bin/omp は本体の native library のために LD_LIBRARY_PATH を追加
  # その LD_LIBRARY_PATH は agent が起動する command と MCP server と browser にも継承
  # 別の glibc で build された pulseaudio などの読み込みにより Chromium や qemu が `GLIBC_2.43 not found` で停止（2026-10-27〜11-26 に 7 project の 21 session）
  # 本体が必要とする library は RUNPATH で解決
  # wrapper が足していた pulseaudio と pipewire は音声出力（say）と Wayland の画面取得が dlopen するだけの library
  # 音声出力（say）と Wayland の画面取得は利用者が不要と判断したため不使用
  ompExecutable = pkgs.writeShellScript "dotfiles-omp" ''
    if [ -x ${lib.escapeShellArg "${ompProfile}/bin/omp"} ]; then
      wrapped=${lib.escapeShellArg "${ompProfile}/bin/omp"}
    else
      wrapped=${lib.getExe' llmAgents.omp "omp"}
    fi
    package=$(${lib.getExe' pkgs.coreutils "readlink"} -f -- "$wrapped")
    package=''${package%/bin/omp}
    # package の wrapper が設定していた値
    # dotfiles-omp-update による版の更新
    export PI_SKIP_VERSION_CHECK=1
    # 呼び出し側が PI_CONFIG_FILES を置いたとき（空を含む）の指定への従属
    # 管理する設定の追加なし
    if [ -z "''${PI_CONFIG_FILES+set}" ] && [ -f ${lib.escapeShellArg ompManagedPath} ]; then
      export PI_CONFIG_FILES=${lib.escapeShellArg ompManagedPath}
    fi
    # 利用者の既定の設定で動く OMP だけへの broker の付与
    # 別の設定 directory や profile での親の session から継いだ URL の除去
    # 呼び出し側が別の broker を指定したときのその指定への従属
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

  # memory の会計と上限のためだけに agent の process tree を agents.slice の scope に配置
  # agents.slice の pressure で oomd が止める順は session より heavy-run の走行が先（choom -n 500 と同じ順）
  # 2026-12-13 に agents.slice の pressure で oomd が pgscan の最も多かった 1 GiB の session の scope を会話ごと停止
  # 子の一つが kernel の OOM で殺されると systemd の既定（OOMPolicy=stop）では scope の残りも停止
  # 2026-12-31 に session の中で走った 8.1 GiB のテストが agents.slice の上限で殺され会話も停止
  # systemd-run は既定で引数の中の ${名前} を自分の環境で置き換え
  # 依頼文や command を届いたまま渡すため置き換えを抑止
  # user manager に届かないときも起動を許可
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
  # session の終了後も数時間残る MSBuild の node と build server の再利用の禁止
  buildEnvironment = ''
    export MSBUILDDISABLENODEREUSE=1
    export DOTNET_CLI_USE_MSBUILD_SERVER=0
  '';
  ompWrapper = sliceWrapper {
    name = "omp";
    environment = buildEnvironment + ''
      export PUPPETEER_EXECUTABLE_PATH=${ompBrowser}
      # WSL の停止で閉じた pane を `omp --resume <session file>` で開いても途中の turn を続けない Orca の挙動
      # 2026-12-23 に利用者が 8 session 以上へ同じ文を貼って再開させた事例
      # 同じ session を開き落ちた turn だけを続ける --restore
      # 終わった turn と失敗した turn と利用者が止めた turn を続けない --restore
      # 続けずに開くときの `omp -r <session file>` の使用
      if [ "$#" -eq 2 ] && [ "$1" = --resume ] && [ -n "$2" ] && [ "''${2#-}" = "$2" ] && [ -t 0 ] && [ -t 1 ]; then
        set -- --restore "$2"
      fi
    '';
    executable = ompExecutable;
  };

  # Antigravity CLI
  # 日次の更新が検証済みの世代を置く profile の優先
  # profile が無いときの flake の固定版の使用
  # store の本体を書き換えられない自己更新の停止
  # dotfiles-agy-update による版の更新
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
    # 全 session と subagent の prompt へ入り Skill を入口にする経路と別の初手を指示する server の instructions の除外
    mcpServers = lib.mapAttrs (_: server: { instructions = false; } // server) cfg.agents.mcpServers;
  };
  # 同じ server を読む agy
  # OMP 固有の instructions と type を持たない agy の server 設定
  # stdio の command・args・env・cwd と http の url のそのままの読み込み
  agyMcpConfig = (pkgs.formats.json { }).generate "agy-mcp-config.json" {
    mcpServers = lib.mapAttrs (
      _: server:
      removeAttrs server [
        "instructions"
        "type"
      ]
    ) cfg.agents.mcpServers;
  };

  # 日次での最新の profile への配置と起動できない世代の巻き戻し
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
      # 起動した時の版で動き続ける broker のための session と同じ版での起動し直し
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
        # ~/.local/bin に同名の command を置く client の native installer や古い供給の残り
        # それより前の専用 directory からの wrapper の解決
        # 2026-11-26 の切替で ~/.local/bin/omp が旧版の 18.10.4 を起動した事例
        home.sessionPath = lib.mkBefore [ "$HOME/${wrapperDirectory}" ];

        home.file = {
          ".omp/agent/AGENTS.md".source = policy;
          # AGENTS.md を継承せず RULES.md だけを読む omp の task subagent
          ".omp/agent/RULES.md".source = link (checkoutPath "RULES.md");
          # 出力が条件に合ったときだけ差し込む TTSR rule
          # checkout への directory ごとの link による rebuild なしの編集の反映
          ".omp/agent/rules".source = link (checkoutPath "rules");
          ".omp/agent/agents/implementer.md".source = link (checkoutPath "subagents/implementer.md");
          ".omp/agent/mcp.json".source = mcpConfig;
          ".omp/agent/managed.yml".source = ompManagedConfig;
          # hook directory の中の symlink を読み込まない omp
          # file ごとに symlink を張る Home Manager のための実 file の directory ごとの配備
          ".omp/agent/hooks/pre".source = hookDirectory;
          # agy（Antigravity CLI と App）にも渡す同じ方針・MCP server・skill
          # mcp_config.json が store の file のため agy mcp add と /mcp での有効・無効の切替は利用不可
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
                # 認証する provider はすべて組込みのため extension は読み込み対象外
                ExecStart = "${ompExecutable} auth-broker serve --bind=${ompBrokerAddress} --no-extensions";
                Restart = "always";
                RestartSec = 5;
                # 停止の合図を受けた broker が進行中の refresh の保存を待つ時間は最大 125 秒
                # 保存前に broker を強制終了すると残る使用済みの refresh token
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
              # 配備直後は profile がなく flake の固定版で起動するため timer の開始直後に最新版を導入
              OnActiveSec = "1min";
              Persistent = true;
            };
            Install.WantedBy = [ "timers.target" ];
          }
        ) agentUpdates;
      };
  };
}
