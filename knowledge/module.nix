{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.dotfiles;
  ws = cfg.workstation;
  apiUrl = "http://127.0.0.1:3111";
  memory = pkgs.callPackage ./memory/package.nix { inherit apiUrl; };
  modelConfig = import ./omp-model-routing.nix { inherit pkgs; };
  sessionsRoot = "${ws.homeDir}/.omp/agent/sessions";
  limitSeconds = 6 * 60 * 60;

  /**
    非対話 job の worker
    name: worker の command 名
    template: `@name@` を vars の値で置き換える entry script
  */
  mkWorker =
    name: template: vars:
    pkgs.writeShellApplication {
      inherit name;
      runtimeInputs = [ pkgs.git ];
      text = builtins.replaceStrings (map (key: "@${key}@") (
        builtins.attrNames vars
      )) (builtins.attrValues vars) (builtins.readFile template);
    };

  /**
    timer と手動の起動で同じ実行を共有する job
    どちらも agents.slice の service として実行
    上限時間を過ぎると systemd が service の cgroup ごと実行を停止
    二重実行の禁止
  */
  mkJob =
    {
      name,
      description,
      worker,
      onCalendar,
    }:
    let
      busyStatus = 75;
      run = pkgs.writeShellScript "${name}-run" ''
        exec ${lib.getExe' pkgs.util-linux "flock"} --nonblock --conflict-exit-code ${toString busyStatus} \
          "''${XDG_RUNTIME_DIR:?}/${name}.lock" \
          ${lib.getExe worker} --omp ${cfg.agents.ompExecutable} "$@"
      '';
      environment = [ "SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt" ];
    in
    {
      command = pkgs.writeShellApplication {
        inherit name;
        text = ''
          exec ${config.systemd.package}/bin/systemd-run --user --wait --pipe --collect --quiet \
            --expand-environment=no --slice=agents.slice --unit="${name}-manual-$$" \
            --property=RuntimeMaxSec=${toString limitSeconds} \
            ${lib.concatMapStrings (value: "--setenv=${value} ") environment}-- ${run} "$@"
        '';
      };
      services.${name} = {
        Unit = {
          Description = description;
          # 配備の切替時に行う変更のあった unit の停止と再起動
          # 完了まで戻らない oneshot の起動
          # 実行中の job があると切替が期限切れで失敗するため再起動は不可
          X-SwitchMethod = "keep-old";
        };
        Service = {
          Type = "oneshot";
          Slice = "agents.slice";
          ExecStart = toString run;
          KillMode = "control-group";
          TimeoutStartSec = limitSeconds;
          # 手動実行と重なった定時起動は失敗判定の対象外
          SuccessExitStatus = busyStatus;
          Environment = environment;
        };
      };
      timers.${name} = {
        Unit.Description = "${description}の定時起動";
        Timer = {
          OnCalendar = onCalendar;
          Persistent = true;
        };
        Install.WantedBy = [ "timers.target" ];
      };
    };

  journalName = "dotfiles-agent-journal";
  # 深夜の作業を前日に含めるため暦日の境目ではなく朝に設ける日付の区切り
  journalStartHour = 6;
  journal = mkJob {
    name = journalName;
    description = "omp の技術的な知見を agent-journal に集積";
    onCalendar = "*-*-* ${lib.fixedWidthNumber 2 journalStartHour}:00:00";
    worker = mkWorker "${journalName}-worker" ./journal/package/entry.sh (
      modelConfig
      // {
        python = lib.getExe pkgs.python3;
        source = "${./journal/package}";
        zoneinfo = "${pkgs.tzdata}/share/zoneinfo";
        inherit sessionsRoot;
        journalDir = "${ws.environmentDir}/agent-journal";
        inherit (cfg.knowledge.journal) machineName;
        timeZone = config.time.timeZone;
        startHour = toString journalStartHour;
        lookbackDays = "7";
        memory = lib.getExe memory;
        memoryState = "${ws.homeDir}/.local/state/dotfiles-wsl/journal-memory.json";
      }
    );
  };

  harvestName = "dotfiles-agent-memory-harvest";
  harvest = mkJob {
    name = harvestName;
    description = "omp の利用者の訂正と決定を project memory に保存";
    # 定額枠の中で model の呼び出しを日に数回に抑える一日分のまとめ読み
    onCalendar = "*-*-* 07:00:00";
    worker = mkWorker "${harvestName}-worker" ./harvest/package/entry.sh (
      modelConfig
      // {
        python = lib.getExe pkgs.python3;
        source = "${./harvest/package}";
        journal = "${./journal/package}";
        inherit sessionsRoot;
        stateFile = "${ws.homeDir}/.local/state/dotfiles-wsl/memory-harvest.json";
        lookbackDays = "7";
        memory = lib.getExe memory;
      }
    );
  };

  enabledJobs =
    lib.optional cfg.knowledge.journal.enable journal
    ++ lib.optional cfg.knowledge.harvest.enable harvest;

  # Hindsight の backend
  hindsightModels = import ./hindsight/models.nix { inherit pkgs; };
  hindsightRepository = "ghcr.io/vectorize-io/hindsight";
  hindsightVersion = "0.10.3";
  hindsightDigest = "sha256:5b6ef2b892703f0e82c448786349c88db60f06d8c9190432b68af00ce6dc45e3";
  commandCodeKey = "commandcode/api_key";
  commandCodeEnrolled = builtins.elem commandCodeKey cfg.secrets.paths;
  gpu = cfg.knowledge.gpuReranking;
  localReranker = prefix: ''
    ${prefix}_PROVIDER=local
    ${prefix}_LOCAL_MODEL=/opt/hindsight/models/reranker
    ${prefix}_LOCAL_TRUST_REMOTE_CODE=false
    ${prefix}_LOCAL_TIMEOUT=4
    ${prefix}_LOCAL_BATCH_SIZE=8
    ${prefix}_LOCAL_MAX_CONCURRENT=8
  '';
  gpuDocker = import ./hindsight/gpu.nix {
    inherit
      pkgs
      lib
      hindsightVersion
      localReranker
      ;
    docker = config.virtualisation.docker.package;
  };
in
{
  options.dotfiles.knowledge = {
    memory = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      description = "Hindsight を backend とする project memory の CLI `dotfiles-memory`。";
    };
    journal = {
      enable = lib.mkEnableOption "OMPの記録からの技術的な知見の集積";
      machineName = lib.mkOption {
        type = lib.types.strMatching "[A-Za-z0-9][A-Za-z0-9._-]*";
        default = config.networking.hostName;
        defaultText = lib.literalExpression "config.networking.hostName";
        description = "journal の file 名 `<yyyy>/<MMdd>/<機械名>.md` に使う機械名。既存の名前を引き継ぐ host は host の file で宣言する。";
      };
    };
    harvest.enable = lib.mkEnableOption "OMPの利用者発言からの記憶の収穫";
    gpuReranking = lib.mkEnableOption "WSL の NVIDIA GPU による記憶の採点";
  };

  config = lib.mkIf ws.withSecrets {
    dotfiles.knowledge.memory = memory;

    dotfiles.agents.mcpServers.memory = {
      command = lib.getExe memory;
      args = [ "mcp" ];
    };
    dotfiles.agents.omp.hooks."project-memory.ts" = pkgs.replaceVars ./memory/project-memory.ts {
      memoryBinary = lib.getExe memory;
    };

    environment.systemPackages = [ memory ];

    home-manager.users.${ws.username} = {
      home.packages = map (job: job.command) enabledJobs;
      systemd.user = lib.mkMerge (map (job: { inherit (job) services timers; }) enabledJobs);
    };

    virtualisation.oci-containers.containers.hindsight = {
      image = "${hindsightRepository}:${hindsightVersion}@${hindsightDigest}";
      environmentFiles = [ config.sops.templates."hindsight.env".path ];
      volumes = [
        "hindsight-data:/home/hindsight/.pg0"
        "${hindsightModels.embeddingRoot}:/opt/hindsight/models/embedding:ro"
        "${hindsightModels.rerankerRoot}:/opt/hindsight/models/reranker:ro"
      ];
      ports = [ "127.0.0.1:3111:3111" ];
      extraOptions = [
        "--init"
        # docker の既定の slice は上限の対象外のため user.slice の上限が適用される範囲に配置
        "--cgroup-parent=${ws.memory.supportSlice}"
        "--memory=4g"
        "--shm-size=1g"
        "--stop-timeout=45"
      ];
    };
    systemd.services.docker-hindsight = {
      path = lib.mkIf gpu (lib.mkBefore [ gpuDocker ]);
      serviceConfig = {
        Restart = lib.mkForce "always";
        RestartSec = "5s";
        TimeoutStopSec = lib.mkForce "60s";
      };
    };

    sops.secrets."opencode/go_api_key" = { };
    sops.secrets.${commandCodeKey} = lib.mkIf commandCodeEnrolled { };

    sops.templates."hindsight.env" = {
      mode = "0400";
      owner = "root";
      group = "root";
      restartUnits = [ "docker-hindsight.service" ];
      content = ''
        HINDSIGHT_API_HOST=0.0.0.0
        HINDSIGHT_API_PORT=3111
        HINDSIGHT_API_HEALTH_URL=http://localhost:3111/health/ready
        HINDSIGHT_API_DATABASE_URL=pg0
        # Go の MiniMax で使うのは Chat Completions ではなく Messages API
        HINDSIGHT_API_LLM_PROVIDER=anthropic
        HINDSIGHT_API_LLM_API_KEY=${config.sops.placeholder."opencode/go_api_key"}
        HINDSIGHT_API_LLM_BASE_URL=https://opencode.ai/inference/go/anthropic
        HINDSIGHT_API_LLM_MODEL=minimax-m3
        # Go では x-opencode-session のない要求を 400 で拒否
        # 抽出には会話がないため配備ごとに値を一つに固定
        HINDSIGHT_API_LLM_DEFAULT_HEADERS={"User-Agent":"hindsight/${hindsightVersion} (dotfiles-project-memory)","x-opencode-session":"dotfiles-project-memory"}
        HINDSIGHT_API_RETAIN_LLM_PROVIDER=openai
        HINDSIGHT_API_RETAIN_LLM_MODEL=deepseek-v4.1-flash
        HINDSIGHT_API_RETAIN_LLM_BASE_URL=https://opencode.ai/inference/go/openai/v1
        HINDSIGHT_API_FAIL_ON_EXTRACTION_ERRORS=true
        HINDSIGHT_API_EMBEDDINGS_PROVIDER=local
        HINDSIGHT_API_EMBEDDINGS_LOCAL_MODEL=/opt/hindsight/models/embedding
        HINDSIGHT_API_EMBEDDINGS_LOCAL_TRUST_REMOTE_CODE=false
        # 最初の依頼で想起を待つ時間は最大 8 秒（memory/project-memory.ts）
        # 上位 100 件の処理は 4 秒で切り上げ
        # 残りは融合順で返却
        # batch の合間にしか期限を確認しないため batch を小さく設定
        # 同時に始まる四つの session でそれぞれ二つの想起を並列実行
        HINDSIGHT_API_RERANKER_MAX_CANDIDATES_LOW=100
      ''
      + localReranker "HINDSIGHT_API_RERANKER"
      + lib.optionalString gpu ''
        HINDSIGHT_API_EMBEDDINGS_LOCAL_FORCE_CPU=true
      ''
      # Hindsight が未設定の変数に補う値は最大 16
      # torch では OMP より MKL の値を優先
      + ''
        MKL_NUM_THREADS=6
        OMP_NUM_THREADS=6
        OMP_WAIT_POLICY=PASSIVE
        HINDSIGHT_API_ENABLE_BANK_CONFIG_API=true
        HINDSIGHT_API_LLM_OUTPUT_LANGUAGE=Japanese
        HINDSIGHT_API_WORKER_ID=dotfiles-hindsight
        HINDSIGHT_ENABLE_CP=false
        HF_HUB_OFFLINE=1
        TRANSFORMERS_OFFLINE=1
      ''
      + lib.optionalString commandCodeEnrolled ''
        HINDSIGHT_API_RETAIN_LLM_STRATEGY={"mode":"failover"}
        HINDSIGHT_API_RETAIN_LLM_MAX_RETRIES=0
        HINDSIGHT_API_RETAIN_LLM_1_PROVIDER=openai
        HINDSIGHT_API_RETAIN_LLM_1_API_KEY=${config.sops.placeholder.${commandCodeKey}}
        HINDSIGHT_API_RETAIN_LLM_1_BASE_URL=https://api.commandcode.ai/provider/v1
        HINDSIGHT_API_RETAIN_LLM_1_MODEL=deepseek/deepseek-v4.1-flash
        # CommandCode でも CommandCode-Session-Id のない要求を 400 で拒否
        HINDSIGHT_API_RETAIN_LLM_1_DEFAULT_HEADERS={"User-Agent":"hindsight/${hindsightVersion} (dotfiles-project-memory)","CommandCode-Session-Id":"dotfiles-project-memory"}
        HINDSIGHT_API_RETAIN_LLM_1_MAX_RETRIES=1
      '';
    };
  };
}
