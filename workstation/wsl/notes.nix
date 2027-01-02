{
  config,
  lib,
  pkgs,
  ...
}:

let
  ws = config.dotfiles.workstation;
  cfg = ws.wsl.notes;
  # ドライブ直下の指定や相対指定は不可
  # Windows 側での実ディレクトリとリンクの検査
  directory = lib.types.addCheck lib.types.str (
    value:
    builtins.match ''[a-zA-Z]:\\[^/\\:*?"<>|%[:cntrl:]]+(\\[^/\\:*?"<>|%[:cntrl:]]+)*'' value != null
    && lib.all (part: !(lib.hasSuffix "." part || lib.hasSuffix " " part)) (lib.splitString "\\" value)
  );
  path =
    description:
    lib.mkOption {
      type = lib.types.nullOr directory;
      default = null;
      inherit description;
    };
  layout = {
    inherit (cfg.paths) notes tools;
    drive = if cfg.sync then cfg.paths.drive else null;
    repository = if cfg.backup then cfg.paths.repository else null;
  };
  roots = map (p: "${lib.toLower p}\\") (lib.filter (p: p != null) (builtins.attrValues layout));
  password = "notes/restic_password";
in
{
  options.dotfiles.workstation.wsl.notes = {
    enable = lib.mkEnableOption "Windows での Obsidian の利用";
    sync = lib.mkEnableOption "Google ドライブとの双方向同期";
    backup = lib.mkEnableOption "restic によるノートのバックアップと復旧";
    paths = {
      notes = path "保管庫をまとめたフォルダー。";
      tools = path "Windows に道具を配置するフォルダー。";
      drive = path "同期先の Google ドライブ上のフォルダー。";
      repository = path "バックアップ用の restic リポジトリ。";
    };
  };

  config.assertions = [
    {
      assertion = !cfg.enable || ws.profile == "personal";
      message = "Windows のノート連携には personal が必要です。";
    }
    {
      assertion = cfg.enable || !(cfg.sync || cfg.backup);
      message = "ノートの同期・バックアップには wsl.notes.enable が必要です。";
    }
    {
      assertion =
        !cfg.enable
        || (
          layout.notes != null
          && layout.tools != null
          && (!cfg.sync || layout.drive != null)
          && (!cfg.backup || layout.repository != null)
        );
      message = "wsl.notes.paths に notes と tools、同期には drive、バックアップには repository を指定してください。";
    }
    {
      assertion = !cfg.enable || lib.all (root: lib.count (lib.hasPrefix root) roots == 1) roots;
      message = "保管庫、道具、同期先、バックアップ先には互いに重ならないフォルダーを指定してください。";
    }
    {
      assertion = !cfg.backup || builtins.elem password config.dotfiles.secrets.paths;
      message = "ノートのバックアップには SOPS の ${password} が必要です。";
    }
  ];

  config.environment.etc = lib.mkIf cfg.enable {
    "dotfiles/notes.json".source = pkgs.writeText "notes.json" (builtins.toJSON layout);
  };
  # Windows のユーザーごとに登録し直す DPAPI の鍵
  # 復旧時も同じパスワードを使用
  config.sops.secrets.${password} = lib.mkIf cfg.backup { owner = ws.username; };
}
