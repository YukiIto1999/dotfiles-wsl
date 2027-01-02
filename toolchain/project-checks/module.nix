{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.dotfiles;
  ws = cfg.workstation;
  # 照合の答えを得られなかった場合の終了状態
  # 照合が成り立たなかった場合と区別し時間を置いて再試行
  unansweredStatus = 75;

  check = lib.types.submodule {
    options = {
      description = lib.mkOption {
        type = lib.types.str;
        description = "unit の説明に出す、照合する内容。";
      };
      repository = lib.mkOption {
        type = lib.types.strMatching "https://[^[:space:]]+";
        description = "初回構築で directory に取得するリポジトリの公開可能な URL。";
      };
      directory = lib.mkOption {
        type = lib.types.str;
        description = "command を実行する project の checkout。";
      };
      command = lib.mkOption {
        type = lib.types.str;
        description = "checkout で実行する shell command。照合が成り立たなければ 0 以外で終わり、答えを得られなかっただけなら 75 で終わる。";
      };
      packages = lib.mkOption {
        type = lib.types.listOf lib.types.package;
        default = [ ];
        description = "command の PATH に置く package。";
      };
      onCalendar = lib.mkOption {
        type = lib.types.str;
        default = "daily";
        description = "定時の起動の systemd の calendar 式。";
      };
    };
  };

  unitName = name: "dotfiles-check-${name}";

  service =
    name: spec:
    lib.nameValuePair (unitName name) {
      Unit = {
        Description = spec.description;
        # 配備の切替時は再試行待ちの oneshot を再起動せず完了待ちを回避
        X-SwitchMethod = "keep-old";
        # 答えを得られずに終了した場合は再試行を数回に制限
        # その後は失敗のまま次の定時起動まで待機
        StartLimitIntervalSec = "12h";
        StartLimitBurst = 4;
      };
      Service = {
        Type = "oneshot";
        Slice = "agents.slice";
        WorkingDirectory = spec.directory;
        ExecStart = lib.getExe (
          pkgs.writeShellApplication {
            name = "${unitName name}-run";
            runtimeInputs = spec.packages;
            text = spec.command;
          }
        );
        Environment = [ "SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt" ];
        RestartForceExitStatus = unansweredStatus;
        RestartSec = "1h";
      };
    };

  timer =
    name: spec:
    lib.nameValuePair (unitName name) {
      Unit.Description = "${spec.description}の定時起動";
      Timer = {
        OnCalendar = spec.onCalendar;
        Persistent = true;
      };
      Install.WantedBy = [ "timers.target" ];
    };
in
{
  # 固定した依存の取り下げなど project の内容ではなく外部の状態に依存する照合
  # commit の受入時は判定の対象外
  # unit の失敗として残る照合の失敗
  # dotfiles-doctor では FAIL と表示
  options.dotfiles.toolchain.projectChecks = lib.mkOption {
    type = lib.types.attrsOf check;
    default = { };
    description = "project の checkout で定時に実行する照合。unit 名は `dotfiles-check-<名前>`。";
  };

  config.home-manager.users.${ws.username}.systemd.user = {
    services = lib.mapAttrs' service cfg.toolchain.projectChecks;
    timers = lib.mapAttrs' timer cfg.toolchain.projectChecks;
  };
}
