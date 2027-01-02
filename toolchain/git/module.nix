{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.dotfiles;
  homeRelativePath = lib.types.addCheck lib.types.str (
    value:
    value != ""
    && builtins.match "[^[:cntrl:]]*" value != null
    && !lib.hasPrefix "/" value
    && !lib.hasSuffix "/" value
    && builtins.all (segment: segment != "" && segment != "." && segment != "..") (
      lib.splitString "/" value
    )
  );

  hooks = import ./package.nix { inherit lib pkgs; };

  credentialTokenFile = pkgs.writeShellApplication {
    name = "git-credential-token-file";
    runtimeInputs = [ pkgs.coreutils ];
    text = builtins.readFile ./assets/credential-token-file;
  };
  # gh の helper が返すのは active user の token のみ
  # primary 以外の account が担当する owner は URL の path で判別
  # その account の token file を返す helper への切り替え
  ownerCredentials = lib.concatMapAttrs (
    account: owners:
    lib.genAttrs (map (owner: "https://github.com/${owner}") owners) (_: {
      helper = [
        ""
        "${lib.getExe credentialTokenFile} ${
          lib.escapeShellArg config.sops.secrets."accounts/${account}/token".path
        }"
      ];
    })
  ) cfg.identity.github.owners;
in
{
  options.dotfiles.toolchain.git = {
    scopedIdentities = lib.mkOption {
      type = lib.types.attrsOf (lib.types.nonEmptyListOf lib.types.str);
      default = { };
      example = {
        work = [ "~/projects/business/" ];
      };
      description = "名前ごとの Git identity と、それを選ぶ gitdir glob の一覧。名前は SOPS の `identity/<名前>/` と生成先の file 名に使う。";
    };
    identity = {
      template = lib.mkOption {
        type = lib.types.path;
        readOnly = true;
        internal = true;
        description = "sops template が利用する Git identity source。";
      };
      destinations = {
        default = lib.mkOption {
          type = homeRelativePath;
          readOnly = true;
          internal = true;
          description = "default Git identity の home-relative path。";
        };
        scoped = lib.mkOption {
          type = lib.types.functionTo homeRelativePath;
          readOnly = true;
          internal = true;
          description = "名前を受けて scoped Git identity の home-relative path を返す。";
        };
      };
    };
  };

  # consumer である toolchain/git が一度だけ決める Git 構文と生成先
  config.dotfiles.toolchain.git.identity = {
    template = ./assets/identity.conf;
    destinations = {
      default = ".config/git/identity.conf";
      scoped = name: ".config/git/${name}-identity.conf";
    };
  };

  config.home-manager.users.${cfg.workstation.username} =
    {
      lib,
      osConfig,
      ...
    }:
    let
      inherit (osConfig) dotfiles;
    in
    {
      programs.git = {
        enable = true;
        # GitHub の LFS で画像やフォントを持つ repository（okechika-archive など）の clone と checkout への対応
        lfs.enable = true;
        settings = {
          init.defaultBranch = "main";
          pull.rebase = false;
          core.excludesFile = "~/.config/git/ignore";
          # 全 repository の hook をここで受けて信頼した repository の `.githooks/` へつなぐ dispatcher
          # repository が hooksPath を上書きすると dotfiles の検査ごと外れる dispatcher
          # OMP の commit helper が `~` を展開せず hook を飛ばしたため絶対 path で指定（2026-12-02 の実測）
          core.hooksPath = "${dotfiles.workstation.homeDir}/.config/git/hooks";
          merge.conflictstyle = "diff3";
          include.path = lib.mkIf dotfiles.workstation.withSecrets "${dotfiles.workstation.homeDir}/${dotfiles.toolchain.git.identity.destinations.default}";
          # git が URL に一致した section から file の順に積み上げる helper
          # 空の値が出た時点でそれまでの helper をすべて破棄
          # subsection が名前順に並ぶため owner の section は host 全体の gh の section の後
          credential = ownerCredentials;
        };
        includes = lib.concatLists (
          lib.mapAttrsToList (
            name: gitdirs:
            map (gitdir: {
              condition = "gitdir:${gitdir}";
              path = "${dotfiles.workstation.homeDir}/${dotfiles.toolchain.git.identity.destinations.scoped name}";
            }) gitdirs
          ) dotfiles.toolchain.git.scopedIdentities
        );
      };

      programs.delta = {
        enable = true;
        enableGitIntegration = true;
        options = {
          navigate = true;
          side-by-side = true;
        };
      };

      home.file = {
        # generation 作成時に source を store へ複製
        # rebuild まで Git に反映されない checkout での編集
        ".config/git/ignore".source = ./assets/ignore;
      }
      // lib.mapAttrs' (
        name: hook:
        lib.nameValuePair ".config/git/hooks/${name}" {
          source = lib.getExe hook;
          executable = true;
        }
      ) hooks;
    };

  config.assertions = map (name: {
    assertion = builtins.match "[a-z0-9]+(-[a-z0-9]+)*" name != null && name != "default";
    message = "dotfiles.toolchain.git.scopedIdentities の名前 ${name} は小文字の英数字とハイフンで、default 以外にする";
  }) (builtins.attrNames cfg.toolchain.git.scopedIdentities);
}
