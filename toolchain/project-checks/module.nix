{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.dotfiles;
  ws = cfg.workstation;
  # 照合の答えを得られなかった終了。照合の内容の失敗と分け、時間を置いてやり直す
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
        # 配備の切替が、やり直しを待つ間の oneshot を起こし直して完了まで待たないようにする
        X-SwitchMethod = "keep-old";
        # 答えを得られない終了のやり直しは数回で止め、失敗のまま次の定時の起動を待つ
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
  # project の内容ではなく外の状態に依存し、commit の受入では判定しない照合（固定した依存の取り下げなど）。
  # 失敗は unit の失敗として残り、dotfiles-doctor が FAIL として示す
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
