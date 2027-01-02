{
  config,
  pkgs,
  lib,
  ...
}:

let
  cfg = config.dotfiles.workstation;
  inherit (cfg) wsl;
  wslview = import ./package.nix {
    inherit pkgs lib;
    inherit (wsl) powershellCommand;
  };
  windowsConfigTemplate = ''
    [wsl2]
    defaultVhdSize=${toString cfg.storage.vhd.sizeGiB}GB
  ''
  + lib.optionalString (
    wsl.windowsConfig.memoryGiB != null
  ) "memory=${toString wsl.windowsConfig.memoryGiB}GB\n"
  + lib.optionalString (
    wsl.windowsConfig.processors != null
  ) "processors=${toString wsl.windowsConfig.processors}\n"
  + lib.optionalString (
    wsl.windowsConfig.swapGiB != null
  ) "swap=${toString wsl.windowsConfig.swapGiB}GB\n"
  # wsl.exe の client がなくなっても systemd の service・timer・container を動かし続ける instanceIdleTimeout
  # VM の CPU 使用率が 2 分続けて 0.5% 以下のときだけ動くため作業中の cache を残す autoMemoryReclaim
  # 作業が止まった後に Windows へ少しずつ返す cache
  # cache を一度に全部捨てる既定の dropCache
  + ''

    [general]
    instanceIdleTimeout=-1

    [experimental]
    autoMemoryReclaim=gradual
    sparseVhd=${lib.boolToString cfg.storage.vhd.sparse}
  '';
  wslConfig = pkgs.writeShellApplication {
    name = "dotfiles-wsl-config";
    text = ''
      if [[ $# == 1 && $1 == --help ]]; then
        printf '%s\n' 'Usage: dotfiles-wsl-config' \
          'Print this host .wslconfig template without changing Windows files or running WSL commands.'
        exit 0
      fi
      if [[ $# != 0 ]]; then
        printf '%s\n' 'Usage: dotfiles-wsl-config' >&2
        exit 2
      fi
      printf '%s' ${lib.escapeShellArg windowsConfigTemplate}
    '';
  };

  # drive をつないだまま Windows 側のアプリが volume を作り直すと ENODEV（No such device）で残る古い接続
  # 2026-12-05 に GoogleDriveFS の再起動で発生
  # 読めなくなった drive だけを取り外し次に開くときに再接続
  # 未使用時に drive を外す x-systemd.idle-timeout は不採用
  # root の disk への書き込みの滞りが解消するまで kernel 内で待つ umount（2026-12-31 の計測で 9 分）
  # 待機中は / を bind するどの sandbox（Nix の build・bwrap）も起動不可
  driveLetters = map (drive: lib.toLower (lib.substring 0 1 drive)) wsl.extraDrives;
  driveReconnect = pkgs.writeShellScript "dotfiles-drive-reconnect" ''
    set -euo pipefail

    for letter in ${toString driveLetters}; do
      if systemctl is-active --quiet "mnt-$letter.mount" && ! ls "/mnt/$letter" >/dev/null; then
        echo "<5>/mnt/$letter is unreadable; detaching it so that the next access reconnects"
        ${lib.getExe' pkgs.util-linux "umount"} --lazy "/mnt/$letter"
      fi
    done
  '';

  # Orca などの外部ツールが非ログインシェルで呼び出す標準 POSIX / coreutils コマンド
  coreutilsBins = [
    "base64"
    "basename"
    "cat"
    "chmod"
    "cp"
    "cut"
    "date"
    "dirname"
    "env"
    "false"
    "head"
    "id"
    "ln"
    "ls"
    "mkdir"
    "mktemp"
    "mv"
    "printenv"
    "pwd"
    "readlink"
    "realpath"
    "rm"
    "rmdir"
    "sleep"
    "sort"
    "tail"
    "tee"
    "test"
    "touch"
    "tr"
    "uname"
    "uniq"
    "wc"
    "whoami"
  ];
in
{
  imports = [ ./notes.nix ];

  options.dotfiles.workstation.wsl = {
    distroName = lib.mkOption {
      type = lib.types.str;
      default = "NixOS";
      description = "Windows に登録した WSL distribution 名";
    };
    powershellCommand = lib.mkOption {
      type = lib.types.str;
      default = "/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe";
      description = "Windows 相互操作に使用する PowerShell executable の絶対 path";
    };
    nameservers = lib.mkOption {
      type = lib.types.nonEmptyListOf lib.types.str;
      # WSL の DNS tunneling の受付先
      # hvsocket で Windows の DNS client に渡すため NAT の UDP を通らない経路
      # Windows と VPN の DNS 設定に従う名前解決
      default = [ "10.255.255.254" ];
      description = "systemd-resolved が先頭から使い、応答が無ければ次へ切り替える上流 resolver の一覧";
    };
    extraDrives = lib.mkOption {
      type = lib.types.listOf (lib.types.strMatching "[A-Z]:");
      default = [ ];
      example = [ "G:" ];
      description = "/mnt の drive letter 配下へ追加する非阻害 automount の Windows drive";
    };
    windowsConfig = {
      memoryGiB = lib.mkOption {
        type = lib.types.nullOr lib.types.ints.positive;
        default = null;
        description = "Windows .wslconfig template の VM memory 上限 GiB null は WSL 既定";
      };
      processors = lib.mkOption {
        type = lib.types.nullOr lib.types.ints.positive;
        default = null;
        description = "Windows .wslconfig template の VM processor 数 null は WSL 既定";
      };
      swapGiB = lib.mkOption {
        type = lib.types.nullOr lib.types.ints.unsigned;
        default = null;
        description = "Windows .wslconfig template の disk swap 容量 GiB null は WSL 既定";
      };
    };
  };

  config.assertions = [
    {
      assertion =
        wsl.distroName != "" && !(lib.hasInfix "\n" wsl.distroName) && !(lib.hasInfix "\r" wsl.distroName);
      message = "WSL distroName must be a non-empty single line";
    }
    {
      assertion = builtins.length wsl.extraDrives == builtins.length (lib.unique wsl.extraDrives);
      message = "WSL extraDrives must not contain duplicate drives";
    }
    {
      assertion =
        wsl.windowsConfig.processors == null
        || cfg.nix.maxJobs * cfg.nix.cores <= wsl.windowsConfig.processors;
      message = "Nix maxJobs * cores must not exceed the declared WSL processor count";
    }
  ];

  config.wsl = {
    enable = true;
    defaultUser = cfg.username;
    useWindowsDriver = true;

    # 再起動で失われる binfmt WSLInterop の再登録
    interop.register = true;

    # 非ログイン bash でも coreutils / POSIX コマンドが /bin で探索できるようにリンク
    extraBin =
      (map (name: {
        inherit name;
        src = "${pkgs.coreutils}/bin/${name}";
      }) coreutilsBins)
      ++ [
        {
          name = "grep";
          src = "${pkgs.gnugrep}/bin/grep";
        }
        {
          name = "find";
          src = "${pkgs.findutils}/bin/find";
        }
        {
          name = "xargs";
          src = "${pkgs.findutils}/bin/xargs";
        }
        {
          name = "sed";
          src = "${pkgs.gnused}/bin/sed";
        }
        {
          name = "awk";
          src = "${pkgs.gawk}/bin/awk";
        }
      ];

    wslConf = {
      boot.systemd = true;
      interop.appendWindowsPath = false;
      # systemd-resolved の stub が持つ /etc/resolv.conf
      network.generateResolvConf = false;
    };
  };

  # WSL による各起動要求の systemd user session への同期
  # 自動終了後の次回起動でも先に確立できるように user manager と runtime directory を宣言的に維持
  config.users.users.${cfg.username}.linger = true;
  config.users.users.root.linger = true;

  config.fileSystems = builtins.listToAttrs (
    lib.zipListsWith (drive: letter: {
      name = "/mnt/${letter}";
      value = {
        device = drive;
        fsType = "drvfs";
        options = [
          "rw"
          "nofail"
          "x-systemd.automount"
          "x-systemd.mount-timeout=10s"
        ];
      };
    }) wsl.extraDrives driveLetters
  );

  config.systemd.services.dotfiles-drive-reconnect = lib.mkIf (wsl.extraDrives != [ ]) {
    description = "Detach Windows drives whose connection has gone stale";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = driveReconnect;
      # 毎分の開始と終了を journal に残さない設定
      LogLevelMax = "notice";
    };
  };
  config.systemd.timers.dotfiles-drive-reconnect = lib.mkIf (wsl.extraDrives != [ ]) {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "1min";
      OnUnitActiveSec = "1min";
    };
  };

  # 新しい flow の最初の packet を時々落とす WSL の NAT（2026-11-27 の計測で 0.2〜0.8%）
  # そのたびに発生していた glibc の 5 秒待ち
  # キャッシュしない nsncd の前にキャッシュを担う systemd-resolved を配置
  # 上流の先頭には NAT を通らない WSL の DNS tunneling を指定
  config.networking.nameservers = wsl.nameservers;
  config.services.resolved = {
    enable = true;
    settings.Resolve = {
      # NAT の内側に応答する相手がいないため multicast による名前解決の問い合わせは送信対象外
      LLMNR = false;
      MulticastDNS = false;
    };
  };

  config.environment.systemPackages = [
    wslview
    wslConfig
  ];
}
