{
  config,
  lib,
  ...
}:

let
  cfg = config.dotfiles.workstation;
  cargoHome = ".local/share/cargo";
  # 既定で home 直下に置く道具の cache と data を XDG の場所へ寄せる。
  # 再取得できる cache は ~/.cache、資格情報や設定も置き得る home は ~/.local/share に置く
  toolDirectories = {
    NUGET_PACKAGES = "$HOME/.cache/nuget/packages";
    npm_config_cache = "$HOME/.cache/npm";
    BUN_INSTALL_CACHE_DIR = "$HOME/.cache/bun";
    # Bun の実行時の変換の cache は install の cache とは別の変数で、未設定だと ~/.bun/install/cache/@t@ に置かれる
    BUN_RUNTIME_TRANSPILER_CACHE_PATH = "$HOME/.cache/bun/transpiler";
    CARGO_HOME = "$HOME/${cargoHome}";
    GRADLE_USER_HOME = "$HOME/.local/share/gradle";
  };
in
{
  # Home Manager の activation は複数 unit の資材を配備する横断の入口
  config.environment.localBinInPath = true;
  config.home-manager.useGlobalPkgs = true;
  config.home-manager.useUserPackages = true;
  config.home-manager.backupFileExtension = "hm-back";
  # 退避先が既にあると Home Manager は activation を止める。旧構成は dotfiles-cleanup で古い退避を消して解いていたため、
  # 同じ結果を標準の option で自動にし、最新の退避を一つだけ残す
  config.home-manager.overwriteBackup = true;

  config.home-manager.users.${cfg.username} = _: {
    home.stateVersion = "25.11";

    home.sessionVariables = toolDirectories // {
      BROWSER = "wslview";
    };
    # login shell を通らない user service の build も同じ場所を使う
    systemd.user.sessionVariables = toolDirectories;
    home.sessionPath = [ "$HOME/.local/bin" ];

    # test は dev を継承する。プロジェクトが test で指定した値は上書きしない。
    home.file."${cargoHome}/config.toml".text = ''
      [profile.dev]
      debug = "line-tables-only"
      incremental = false
    '';

    programs =
      lib.genAttrs
        [
          "gh"
          "bash"
          "fzf"
          "zoxide"
          "bat"
          "eza"
        ]
        (_: {
          enable = true;
        })
      // {
        atuin = {
          enable = true;
          enableBashIntegration = true;
          settings = {
            auto_sync = false;
            update_check = false;
          };
        };
        direnv = {
          enable = true;
          enableBashIntegration = true;
          nix-direnv.enable = true;
        };
      };
  };
}
