{
  description = "NixOS on WSL2";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    nixpkgs-unstable.url = "github:NixOS/nixpkgs/7fd4004d0511991fff3a0524856a9be09e28c5f0";

    nixos-wsl.url = "github:nix-community/NixOS-WSL/release-26.05";
    nixos-wsl.inputs.nixpkgs.follows = "nixpkgs";

    home-manager.url = "github:nix-community/home-manager/release-26.05";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";

    sops-nix.url = "github:Mic92/sops-nix";
    sops-nix.inputs.nixpkgs.follows = "nixpkgs";

    devenv.url = "github:cachix/devenv/b904dcb51fe48c30db250038241507f60752f222";

    # client binary の供給元
    # provider 自身が固定した nixpkgs と Bun を使うため host の nixpkgs への follows を除外
    llm-agents.url = "github:numtide/llm-agents.nix";

    orca = {
      url = "github:stablyai/orca/48fcb4dfa59a0b145779a98f6d92c2890ef58262";
      flake = false;
    };

    mattSkills = {
      url = "github:mattpocock/skills/4588b32ecab9ecc9fc8cc6b6c5e7d675b6004b0d";
      flake = false;
    };

    pstackSkills = {
      url = "github:cursor/plugins/7a583913eb1b8d1a0ee76753d1a2cf072e7b54f9";
      flake = false;
    };

    chromeDevtoolsMcp = {
      url = "tarball+https://registry.npmjs.org/chrome-devtools-mcp/-/chrome-devtools-mcp-1.10.1.tgz";
      flake = false;
    };

    dotnetSkills = {
      url = "github:dotnet/skills/0dcd43ceb15e15a2c45dd54075fbcf3a30632154";
      flake = false;
    };

    explainerSkills = {
      url = "github:mizchi/explainer/578defba7249fde5366689424ed6017f76b5598b";
      flake = false;
    };

    modernWebGuidance = {
      url = "github:GoogleChrome/modern-web-guidance/650eb83619134adb947b1ee8755e6511270bc444";
      flake = false;
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      nixos-wsl,
      home-manager,
      sops-nix,
      ...
    }@inputs:
    let
      system = "x86_64-linux";
      inherit (nixpkgs) lib;
      pkgs = nixpkgs.legacyPackages.${system};

      # host 名と networking.hostName になる hosts/ の file 名
      hostNames = map (lib.removeSuffix ".nix") (
        builtins.attrNames (
          lib.filterAttrs (name: type: type == "regular" && lib.hasSuffix ".nix" name) (
            builtins.readDir ./hosts
          )
        )
      );
      mkHost =
        hostName:
        lib.nixosSystem {
          specialArgs = { inherit self inputs; };
          modules = [
            { nixpkgs.pkgs = pkgs; }
            nixos-wsl.nixosModules.default
            sops-nix.nixosModules.sops
            home-manager.nixosModules.home-manager
            ./workstation/module.nix
            ./secrets/sops/module.nix
            ./identity/module.nix
            ./toolchain/module.nix
            ./agents/module.nix
            ./knowledge/module.nix
            ./hosts/${hostName}.nix
            { networking.hostName = hostName; }
          ];
        };
      nixosConfigurations = lib.genAttrs hostNames mkHost;
      hostConfig = nixosConfigurations.nixos.config;
      publicConfig = nixosConfigurations.public.config;
      bootstrap = pkgs.callPackage ./workstation/bootstrap/package.nix { inherit nixosConfigurations; };

      source = self;
      heavyRun = pkgs.callPackage ./toolchain/package/heavy-run/package.nix { };
      gitHooks = pkgs.linkFarm "git-hooks" (
        lib.mapAttrs (_: lib.getExe) (import ./toolchain/git/package.nix { inherit lib pkgs; })
      );
      runCheck =
        name: nativeBuildInputs: script:
        pkgs.runCommandLocal "check-${name}" { inherit nativeBuildInputs; } ''
          set -euo pipefail
          export HOME="$TMPDIR/home"
          mkdir -p "$HOME"
          ${script}
          touch "$out"
        '';
      memoryRuntime = hostConfig.dotfiles.knowledge.memory.override {
        apiUrl = "http://127.0.0.1:18082";
      };
      ompManagedConfig =
        hostConfig.home-manager.users.${hostConfig.dotfiles.workstation.username}.home.file.".omp/agent/managed.yml".source;
    in
    {
      inherit nixosConfigurations;

      packages.${system} = {
        inherit bootstrap;
        inherit (pkgs) age git sops;
        sops-check = pkgs.callPackage ./secrets/sops/check/package.nix { };
        migrate = pkgs.callPackage ./workstation/migration/package.nix { };
        anode-windows = pkgs.callPackage ./toolchain/package/anode.nix { };
      };

      checks.${system} = {
        # disk が混んでも判定が変わらない nixfmt の直接呼び出し
        # file の列挙が 10 秒を超えると整形の良否にかかわらず失敗する treefmt の回避
        format = runCheck "format" [ pkgs.nixfmt ] "find ${source} -name '*.nix' -exec nixfmt --check {} +";
        statix = runCheck "statix" [ pkgs.statix ] "statix check --config ${source}/statix.toml ${source}";
        deadnix = runCheck "deadnix" [ pkgs.deadnix ] "deadnix --fail ${source}";
        shellcheck = runCheck "shellcheck" [ pkgs.shellcheck ] ''
          cd ${source}
          shellcheck --shell=bash \
            workstation/wsl/impl/wslview.sh \
            workstation/wsl/impl/smoke-windows.sh \
            workstation/rebuild/rebuild.sh \
            workstation/doctor/doctor.sh \
            workstation/storage/impl/disk-queue.sh \
            workstation/storage/fixture.sh \
            toolchain/git/assets/hooks/* \
            toolchain/git/assets/credential-token-file \
            toolchain/git/fixtures/hooks.sh \
            toolchain/package/aspire-dashboard.sh \
            toolchain/package/heavy-run/heavy-run.sh \
            toolchain/package/heavy-run/fixture.sh \
            knowledge/journal/package/entry.sh \
            knowledge/harvest/package/entry.sh
        '';
        # system の build を省いた各機体の構成の評価だけの強制
        evaluation = pkgs.writeText "nixos-toplevel-drv-paths" (
          lib.concatMapStringsSep "\n" (
            host:
            builtins.unsafeDiscardStringContext nixosConfigurations.${host}.config.system.build.toplevel.drvPath
          ) hostNames
        );
        host-roles = pkgs.callPackage ./workstation/bootstrap/roles-test.nix {
          inherit nixosConfigurations;
        };
        sops-policy = self.packages.${system}.sops-check.policyTest;
        bootstrap-age-key = self.packages.${system}.sops-check.keyTest;
        migration = self.packages.${system}.migrate.tests;
        bootstrap =
          assert publicConfig.sops.secrets == { } && publicConfig.sops.templates == { };
          assert !(publicConfig.virtualisation.oci-containers.containers ? hindsight);
          assert !(publicConfig.dotfiles.agents.mcpServers ? memory);
          assert hostConfig.virtualisation.oci-containers.containers ? hindsight;
          runCheck "bootstrap" [
            pkgs.git
            pkgs.python3
          ] "python3 -B ${./workstation/bootstrap}/bootstrap_test.py ${bootstrap.plans}";
        repositories = runCheck "repositories" [
          pkgs.git
          pkgs.python3
        ] "python3 -B ${./workstation/bootstrap}/repositories_test.py";
        doctor = runCheck "doctor" [ pkgs.python3 ] ''
          python3 -IB -m unittest discover -s ${./workstation/doctor} -p '*_test.py'
        '';
        git-hooks =
          runCheck "git-hooks"
            [
              pkgs.age
              pkgs.bash
              pkgs.coreutils
              pkgs.git
              pkgs.gnugrep
            ]
            ''
              HOOKS=${gitHooks} \
              GLOBAL_IGNORE=${./toolchain/git/assets/ignore} \
                bash ${./toolchain/git/fixtures/hooks.sh}
            '';
        memory-runtime =
          runCheck "memory-runtime" [ pkgs.git ]
            "${memoryRuntime.python}/bin/python ${./knowledge/memory/runtime_test.py} ${./knowledge/memory/package}";
        # 実機の disk に触れず /sys の代わりに一時 directory を使って適用と復元を確かめるテスト
        disk-queue = runCheck "disk-queue" [ ] ''
          DISK_QUEUE=${
            lib.getExe (pkgs.callPackage ./workstation/storage/package.nix { })
          } bash ${./workstation/storage/fixture.sh}
        '';
        # 配備する bash の承認 pattern の動作
        # 止めるべき command の拒否
        # 自分の process とファイルに絞った command の許可
        bash-interceptor = runCheck "bash-interceptor" [ pkgs.bun ] ''
          cp ${./agents/bash-interceptor.test.ts} bash-interceptor.test.ts
          OMP_MANAGED_CONFIG=${ompManagedConfig} bun test ./bash-interceptor.test.ts
        '';
        # OMP が読む hook を bun で動かすテスト
        # 最初の依頼でだけ行う想起と project の記録
        # 想起と Git の失敗や遅れに妨げられない依頼の処理
        memory-hook = runCheck "memory-hook" [ pkgs.bun pkgs.git pkgs.util-linux ] ''
          cp -r --no-preserve=mode ${./knowledge/memory} hook
          cd hook
          bun test ./project-memory.test.ts
        '';
        journal =
          runCheck "journal"
            [
              pkgs.cmark
              pkgs.git
              pkgs.python3
            ]
            ''
              export PYTHONTZPATH=${pkgs.tzdata}/share/zoneinfo
              python3 ${./knowledge/journal/journal_test.py} ${./knowledge/journal/package}
            '';
        harvest =
          runCheck "harvest" [ pkgs.git ]
            "${pkgs.python3}/bin/python ${./knowledge/harvest/harvest_test.py} ${./knowledge/harvest/package} ${./knowledge/journal/package} ${lib.getExe memoryRuntime}";
        # 一時の repository で judge-diff を走らせるテスト
        # formatter の折り返しと文書は候補から除外
        # 消えた assertion は候補として列挙
        judge-diff =
          runCheck "judge-diff" [ pkgs.git ]
            "${pkgs.python3}/bin/python ${./toolchain/package/judge-diff/judge_diff_test.py} ${./toolchain/package/judge-diff/judge_diff.py}";
        # heavy-run accept の動作
        # 一時的な clone での現在の内容の実行
        # 鍵を使った合格結果だけの再利用
        # 実行後の clone の削除
        heavy-run =
          runCheck "heavy-run"
            [
              pkgs.bash
              pkgs.coreutils
              pkgs.git
              pkgs.util-linux
            ]
            ''
              HEAVY_RUN=${lib.getExe heavyRun} bash ${./toolchain/package/heavy-run/fixture.sh}
            '';
      };

      devShells.${system} = {
        default = pkgs.mkShellNoCC {
          packages = with pkgs; [
            actionlint
            deadnix
            jq
            nixfmt-tree
            shellcheck
            statix
            taplo
            yq
          ];
        };
        statechart = pkgs.mkShellNoCC {
          packages = [ pkgs.nodejs_24 ];
          JAVA = lib.getExe' pkgs.jdk "java";
          TLA2TOOLS = pkgs.fetchurl {
            url = "https://github.com/tlaplus/tlaplus/releases/download/v1.7.4/tla2tools.jar";
            hash = "sha256-k2omIGHJFGlN/WaaVDviRXPEXVqg/yCouWsj0B4FDog=";
          };
          PELE_MODULE = "${
            pkgs.runCommand "pele-1.9.0"
              {
                src = pkgs.fetchurl {
                  url = "https://registry.npmjs.org/pele/-/pele-1.9.0.tgz";
                  hash = "sha512-KUmBt7P5JduVKQaP6FKfXiRgH3LBVIKsmdgPJZU7jD3ye6F+Z8fbms+OjivE7rWY09Qx+5X65VKe/9ywKFJ9Sw==";
                };
              }
              ''
                mkdir -p "$out"
                tar -xzf "$src" --strip-components=1 -C "$out"
              ''
          }/dist/pele.js";
        };
      };

      formatter.${system} = pkgs.nixfmt-tree;
    };
}
