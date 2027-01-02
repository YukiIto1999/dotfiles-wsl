{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.dotfiles;
  ws = cfg.workstation;
  ompDirectory = "${ws.homeDir}/.omp/agent";

  # tsgo と roslyn-ls の別実装向け設定継承を避けるため上流名の流用は不可
  compatibleLspNames = {
    bash = "bashls";
    csharp = "roslyn-ls";
    java = "jdtls";
    nix = "nixd";
    python = "ty";
    rust = "rust-analyzer";
    typescript = "tsgo";
  };
  encodeLsp =
    {
      command,
      args,
      extensions,
      initializationOptions,
    }:
    {
      inherit command args;
      fileTypes = builtins.attrNames extensions;
      rootMarkers = [ "." ];
    }
    // lib.optionalAttrs (initializationOptions != { }) { initOptions = initializationOptions; };
  # OMP 組込みの typescript-native が起動する tsc
  # 起動元は project の node_modules か PATH 上の tsgo への link
  # 同じ project での tsgo との二重常駐
  # 2026-11-28 の book-props でのメモリ使用量は tsc と tsgo がそれぞれ約 240 MB
  duplicateBuiltinLsp = lib.optionalAttrs (cfg.toolchain.lsp ? typescript) {
    typescript-native.disabled = true;
  };
  lspConfig = (pkgs.formats.json { }).generate "omp-lsp.json" (
    lib.mapAttrs' (
      name: server:
      lib.nameValuePair (compatibleLspNames.${name} or "dotfiles-${name}") (
        encodeLsp (removeAttrs server [ "package" ])
      )
    ) cfg.toolchain.lsp
    // duplicateBuiltinLsp
  );

  keyFromEnvironment = name: "!${lib.getExe' pkgs.coreutils "printenv"} ${name}";
  optionalModelProviders = {
    orcarouter = {
      baseUrl = "https://api.orcarouter.ai/v1";
      apiKey = keyFromEnvironment "ORCAROUTER_API_KEY";
      api = "openai-completions";
      models = [
        {
          id = "openai/gpt-4o-mini";
          contextWindow = 128000;
          input = [
            "text"
            "image"
          ];
        }
        {
          id = "openai/gpt-6.1-sol";
          contextWindow = 1050000;
          input = [
            "text"
            "image"
          ];
          reasoning = true;
        }
        {
          id = "anthropic/claude-sonnet-5.5";
          contextWindow = 1000000;
          input = [
            "text"
            "image"
          ];
          reasoning = true;
        }
      ];
    };
    arliai = {
      baseUrl = "https://api.arliai.com/v1";
      apiKey = keyFromEnvironment "ARLIAI_API_KEY";
      api = "openai-completions";
      models = [
        {
          id = "DeepSeek-V4.1-Flash-1017";
          contextWindow = 524288;
          input = [
            "text"
            "image"
          ];
          reasoning = true;
          thinking = {
            mode = "effort";
            efforts = [
              "high"
              "max"
            ];
          };
        }
        {
          id = "Qwen3.8-27B";
          contextWindow = 262144;
          input = [
            "text"
            "image"
          ];
          reasoning = true;
        }
      ];
    };
  };

  keyFromSops =
    secret:
    "!sudo -n env SOPS_AGE_KEY_FILE=/var/lib/sops-nix/key.txt "
    + "${lib.getExe pkgs.sops} --config "
    + lib.escapeShellArg "${ws.dotfilesDir}/secrets/sops/assets/.sops.yaml"
    + " decrypt --extract "
    + lib.escapeShellArg ''["${secret}"]["api_key"]''
    + " "
    + lib.escapeShellArg "${ws.dotfilesDir}/secrets/sops/assets/secrets.json";

  # 標準 provider の google には Gemini API の有料キーを使用
  # 利用料に Google AI プランの月次クレジットを充当
  # Antigravity や Gemini CLI のログインを流用する provider は Google の規約に違反するため使用不可
  sopsCredentials =
    lib.genAttrs [ "keenable" "exa" ] (provider: {
      apiKey = keyFromSops provider;
    })
    // {
      google.apiKey = keyFromSops "gemini";
    };
  modelsSeed = (pkgs.formats.yaml { }).generate "omp-models.yml" {
    providers =
      optionalModelProviders
      // sopsCredentials
      // {
        typesafe.apiKey = keyFromSops "typesafe";
      };
  };

  # 利用者と OMP が書き換える config.yml がないときだけ seed を配置
  # models.yml では既存の provider を残し宣言した任意 provider のうち不足分を追加
  # sops から資格情報を取得する方法の統一
  installOmpFiles = pkgs.writeShellApplication {
    name = "dotfiles-omp-files";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.diffutils
      pkgs.jq
      pkgs.yq
    ];
    text = ''
      directory=${lib.escapeShellArg ompDirectory}
      seed() {
        if [ ! -e "$directory/$1" ] && [ ! -L "$directory/$1" ]; then
          install -Dm600 "$2" "$directory/$1"
        fi
      }
      seed config.yml ${./config.seed.yml}
      seed models.yml ${modelsSeed}

      models=$directory/models.yml
      [ -f "$models" ] && [ ! -L "$models" ] || exit 0
      scratch=$(mktemp -d)
      trap 'rm -rf -- "$scratch"' EXIT
      yq -c . "$models" > "$scratch/input"
      jq -c \
        --argjson optional ${lib.escapeShellArg (builtins.toJSON optionalModelProviders)} \
        --argjson credentials ${lib.escapeShellArg (builtins.toJSON sopsCredentials)} '
          if .providers != null and (.providers | type) != "object"
          then error("OMP model providers must be a mapping")
          else (.providers // {}) as $existing
            | .providers = ($optional + $existing)
            | del(.providers.refuseless | select(
                . == {api: "openai-completions", apiKey, baseUrl: "https://api.refuseless.com/v1",
                      discovery: {type: "openai-models-list"}}
                and (.apiKey // "" | test("^!/nix/store/[a-z0-9]{32}-coreutils-[^/ ]+/bin/printenv REFUSELESS_API_KEY$"))
              ))
            | del(.providers.typesafe | select(
                . == {apiKey, baseUrl: "https://api.typesafe.ai"} and .apiKey != null
              ) | .baseUrl)
            | reduce ($credentials | to_entries[]) as $provider (.;
                .providers[$provider.key].apiKey = $provider.value.apiKey)
          end
        ' "$scratch/input" > "$scratch/merged"
      if ! cmp -s "$scratch/input" "$scratch/merged"; then
        yq -y . "$scratch/merged" > "$scratch/output"
        chmod 600 "$scratch/output"
        mv -T -- "$scratch/output" "$models"
      fi
    '';
  };
in
{
  home-manager.users.${ws.username} =
    { lib, ... }:
    {
      home.file = {
        ".omp/agent/lsp.json".source = lspConfig;
        ".omp/agent/WATCHDOG.yml".source = ./watchdog.yml;
      };
      # 本人のモデルの割り当てと SOPS で鍵を読むコマンドを含む初期設定
      home.activation.ompFiles = lib.mkIf ws.withSecrets (
        lib.hm.dag.entryAfter [ "writeBoundary" ] (lib.getExe installOmpFiles)
      );
    };
}
