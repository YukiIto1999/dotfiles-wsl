{
  config,
  lib,
  pkgs,
  self,
  ...
}:

let
  cfg = config.dotfiles;
  dotnetDiagnostics = pkgs.callPackage ./package/dotnet-diagnostics.nix { };
  aspireCli = pkgs.callPackage ./package/aspire-cli.nix { };
  contextDevKey = "contextdev/api_key";
  contextDevEnrolled = builtins.elem contextDevKey cfg.secrets.paths;
  tcsOcrReleaseKeys = map (name: "tcs-ocr-release/${name}") [
    "nix-signing-key"
    "cosign-signing-key"
    "cosign-signing-key-password"
  ];
  selection = cfg.toolchain.enabledLsp;
  unknownSelection = lib.unique (
    builtins.filter (id: !builtins.hasAttr id cfg.toolchain.lspRegistry) selection
  );
  duplicateSelection = lib.unique (
    builtins.filter (id: lib.count (candidate: candidate == id) selection > 1) selection
  );

  # 採用した registry の定義だけの受け渡し
  # package と client 設定に渡す前にここで未知の ID と重複を拒否
  selectedLsp =
    assert lib.assertMsg (unknownSelection == [ ]) (
      "dotfiles.toolchain.enabledLsp references unregistered language servers: "
      + lib.concatStringsSep ", " unknownSelection
    );
    assert lib.assertMsg (duplicateSelection == [ ]) (
      "dotfiles.toolchain.enabledLsp must not contain duplicate IDs: "
      + lib.concatStringsSep ", " duplicateSelection
    );
    lib.genAttrs selection (id: cfg.toolchain.lspRegistry.${id});

  lspServer = lib.types.submodule {
    options = {
      package = lib.mkOption {
        type = lib.types.package;
        description = "server binary を提供する package。";
      };
      command = lib.mkOption {
        type = lib.types.str;
        description = "PATH 上で起動する実行ファイル名。";
      };
      args = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "server を LSP mode で起動する引数。";
      };
      extensions = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        description = "拡張子から language id への対応。拡張子は . から始める。";
      };

      initializationOptions = lib.mkOption {
        type = lib.types.attrsOf lib.types.anything;
        default = { };
        description = "initialize 時に渡す option。server が定める形で、設定 section の接頭辞は付けない。";
      };
    };
  };
in
{
  imports = [
    ./git/module.nix
    ./project-checks/module.nix
  ];

  # 担当の unit が所有しない全 project 共通の実行ファイル
  options.dotfiles.toolchain.packages = lib.mkOption {
    type = lib.types.attrsOf lib.types.package;
    default = { };
    description = "利用者と agent が PATH 上で使う汎用ツール。project 固有の依存は devenv が持つ。";
  };

  options.dotfiles.toolchain.enabledLsp = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = builtins.attrNames cfg.toolchain.lspRegistry;
    defaultText = lib.literalExpression "builtins.attrNames config.dotfiles.toolchain.lspRegistry";
    description = "この host が採用する language server ID。`dotfiles.toolchain.lspRegistry` に登録済みの ID を重複なく選び、空も許す。既定は登録済みの全 server。";
  };

  # 登録と採用の分離
  # ここに登録しただけでは package も client 設定も配備の対象外
  options.dotfiles.toolchain.lspRegistry = lib.mkOption {
    type = lib.types.attrsOf lspServer;
    internal = true;
    description = "登録済みの language server。対象言語は checkout の実測で決める。";
  };

  # language server の binary
  # 各 CLI が管理する登録形式
  # ここで行う PATH への配置
  options.dotfiles.toolchain.lsp = lib.mkOption {
    type = lib.types.attrsOf lspServer;
    readOnly = true;
    internal = true;
    description = "AI CLI が接続し、PATH へ置く language server。`enabledLsp` が選んだ登録だけを持つ。";
  };

  # 選択の基準は使用量と解決すべき symbol・型の有無
  # file 数が多くても HTML と CSS は採用の対象外
  config.dotfiles.toolchain.lspRegistry = {
    csharp = {
      package = pkgs.roslyn-ls;
      command = "Microsoft.CodeAnalysis.LanguageServer";
      args = [
        "--logLevel"
        "Information"
        "--stdio"
      ];
      extensions.".cs" = "csharp";
    };

    typescript = {
      package = pkgs.typescript-go;
      command = "tsgo";
      args = [
        "--lsp"
        "--stdio"
      ];
      extensions = {
        ".ts" = "typescript";
        ".tsx" = "typescriptreact";
        ".mts" = "typescript";
        ".cts" = "typescript";
        ".js" = "javascript";
        ".jsx" = "javascriptreact";
        ".mjs" = "javascript";
        ".cjs" = "javascript";
      };
    };

    java = {
      package = pkgs.jdt-language-server;
      command = "jdtls";
      extensions.".java" = "java";
    };

    python = {
      package = pkgs.ty;
      command = "ty";
      args = [
        "server"
      ];
      extensions = {
        ".py" = "python";
        ".pyi" = "python";
      };
    };

    rust = {
      package = pkgs.rust-analyzer;
      command = "rust-analyzer";
      extensions.".rs" = "rust";
      # 既定で実行される workspace の build script と proc macro
      # 信頼しない checkout を開いた時点でコードが実行されるため両方とも無効化
      # 接頭辞 rust-analyzer. を取らない initializationOptions
      initializationOptions = {
        cargo.buildScripts.enable = false;
        procMacro.enable = false;
      };
    };

    nix = {
      package = pkgs.nixd;
      command = "nixd";
      extensions.".nix" = "nix";
    };

    bash = {
      package = pkgs.bash-language-server;
      command = "bash-language-server";
      args = [ "start" ];
      extensions = {
        ".sh" = "shellscript";
        ".bash" = "shellscript";
      };
    };
  };

  config.dotfiles.toolchain.lsp = selectedLsp;

  config.dotfiles.toolchain.packages = {
    anode = pkgs.callPackage ./package/anode-interop.nix {
      inherit (cfg.workstation.wsl) powershellCommand;
    };
    context-dev-scrape = pkgs.callPackage ./package/context-dev-scrape.nix {
      apiKeyFile = if contextDevEnrolled then config.sops.secrets.${contextDevKey}.path else null;
    };
    explainer = pkgs.callPackage ./package/explainer/package.nix {
      explainerSource = self.inputs.explainerSkills;
    };
    judge-diff = pkgs.callPackage ./package/judge-diff/package.nix { };
    heavy-run = pkgs.callPackage ./package/heavy-run/package.nix { };
    semgrep = pkgs.callPackage ./package/semgrep.nix { };
    gdb = pkgs.callPackage ./package/gdb.nix { };
    nix-locate = pkgs.callPackage ./package/nix-locate.nix { };
    devenv = self.inputs.devenv.packages.${pkgs.stdenv.hostPlatform.system}.default;
    inherit (dotnetDiagnostics) dotnet-counters dotnet-trace dotnet-stack;
    # 必要時だけ前景で起動する Aspire Dashboard
    # aspire-dashboard が保持する起動ごとの資格情報と一時データ
    aspire-cli = aspireCli;
    aspire-dashboard = pkgs.callPackage ./package/aspire-dashboard.nix { inherit aspireCli; };
    # 採用した版より古い版を stable が持つため pkgs からの供給は不可
    inherit (self.inputs.nixpkgs-unstable.legacyPackages.${pkgs.stdenv.hostPlatform.system})
      betterleaks
      zizmor
      ;

    inherit (pkgs)
      # 言語 runtime
      nodejs_24
      python3
      uv
      # 探索と整形
      ripgrep
      fd
      jq
      yq
      xh
      # 構文検査と整形
      shellcheck
      shfmt
      nixfmt
      ruff
      actionlint
      statix
      deadnix
      treefmt
      # 構文 pattern の検索と一括書き換え
      # 自分で書く pattern
      ast-grep
      # 環境の観測と実行
      btop
      hyperfine
      nvd
      wget
      curl
      vim
      # 性能と system call と derivation の差の調査
      perf
      strace
      nix-diff
      ;
  };

  options.dotfiles.toolchain.tcsOcrReleaseSigning = lib.mkEnableOption "tcs-ocr-beta のリリース署名";
  config.assertions = [
    {
      assertion =
        !cfg.toolchain.tcsOcrReleaseSigning
        || lib.all (key: builtins.elem key cfg.secrets.paths) tcsOcrReleaseKeys;
      message = "リリース署名には本人の構成と SOPS の ${lib.concatStringsSep "、" tcsOcrReleaseKeys} が必要です。";
    }
  ];

  config.sops.secrets = lib.mkMerge [
    # context-dev-scrape の curl が主 user で直接読む key
    # 環境変数と引数を通さない受け渡し
    (lib.mkIf contextDevEnrolled { ${contextDevKey}.owner = cfg.workstation.username; })

    # tcs-ocr-beta の release.sh が主 user で path から読む署名の鍵と password
    (lib.mkIf cfg.toolchain.tcsOcrReleaseSigning (
      lib.genAttrs tcsOcrReleaseKeys (_: {
        owner = cfg.workstation.username;
      })
    ))
  ];

  config.home-manager.users.${cfg.workstation.username} = _: {
    home.packages =
      builtins.attrValues cfg.toolchain.packages
      ++ map (server: server.package) (builtins.attrValues cfg.toolchain.lsp);
  };
}
