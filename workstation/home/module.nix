{
  config,
  lib,
  ...
}:

let
  cfg = config.dotfiles.workstation;
  cargoHome = ".local/share/cargo";
  # 道具が既定で home 直下に置く cache と data の配置先を XDG の場所に統一
  # 再取得できる cache は ~/.cache に配置
  # 資格情報や設定を置く場合もある home は ~/.local/share に配置
  toolDirectories = {
    NUGET_PACKAGES = "$HOME/.cache/nuget/packages";
    npm_config_cache = "$HOME/.cache/npm";
    BUN_INSTALL_CACHE_DIR = "$HOME/.cache/bun";
    # Bun の実行時の変換 cache は install の cache とは別の変数で指定
    # 変数が未設定なら ~/.bun/install/cache/@t@ に配置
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
  # 退避先が既にあると止まる Home Manager の activation
  # 旧構成では dotfiles-cleanup で古い退避を削除して停止を回避
  # 標準の option で同じ処理を自動化し最新の退避を一つだけ保持
  config.home-manager.overwriteBackup = true;

  config.home-manager.users.${cfg.username} = _: {
    home.stateVersion = "25.11";

    home.sessionVariables = toolDirectories // {
      BROWSER = "wslview";
    };
    # login shell を通らない user service の build でも同じ場所を使用
    systemd.user.sessionVariables = toolDirectories;
    home.sessionPath = [ "$HOME/.local/bin" ];

    # dev を継承する test
    # プロジェクトが test で指定した値は上書きの対象外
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
