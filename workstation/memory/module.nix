{
  config,
  pkgs,
  lib,
  ...
}:

let
  cfg = config.dotfiles.workstation.memory;
  zram = {
    algorithm = "lzo-rle";
    priority = 100;
  };
  userMemoryMaxPercent = 100 - cfg.user.hostReservePercent;
  pageblockKbytes = 2048;
  lowmemZones = 2;
  migratetypes = 3;
  khugepagedMinFreeKbytes = lowmemZones * (2 + migratetypes * migratetypes) * pageblockKbytes;
  # WSL の kernel は distro の再起動を越えて旧世代の値を保つため kernel の既定値の宣言の省略は不可
  virtualMemorySysctl = {
    # high watermark に比例する boost が空き block のある zone でも GFP_KERNEL の VMBus ring 確保を watermark で落とすため min と kswapd の間隔の引き上げは不可
    "vm.min_free_kbytes" = khugepagedMinFreeKbytes;
    "vm.watermark_scale_factor" = 10;
    "vm.compaction_proactiveness" = 20;
    # fallback を禁じると unmovable な order-7 の VMBus ring 確保が失敗するため有効化は不可
    "vm.defrag_mode" = 0;
  };
  zramGenerator = "${pkgs.zram-generator.outPath}/lib/systemd/system-generators/zram-generator";
  zramSetup = pkgs.writeShellScript "dotfiles-zram-setup" ''
    set -euo pipefail

    if ${lib.getExe pkgs.gnugrep} -Eq '^(/dev)?/zram0[[:space:]]' /proc/swaps; then
      exit 0
    fi
    ${lib.getExe' pkgs.kmod "modprobe"} zram num_devices=1
    test -b /dev/zram0
    ${zramGenerator} --setup-device zram0
    ${lib.getExe' pkgs.util-linux "swapon"} --priority ${toString zram.priority} /dev/zram0
  '';
  zramTeardown = pkgs.writeShellScript "dotfiles-zram-teardown" ''
    set -euo pipefail

    if ${lib.getExe pkgs.gnugrep} -Eq '^(/dev)?/zram0[[:space:]]' /proc/swaps; then
      exit 0
    fi
    if test -e /sys/block/zram0/reset; then
      ${zramGenerator} --reset-device zram0
    fi
  '';
  percent = value: "${toString value}%";
in
{
  options.dotfiles.workstation.memory = {
    zramMemoryPercent = lib.mkOption {
      type = lib.types.ints.between 1 100;
      default = 25;
      description = "物理 memory に対する zram device size の割合。";
    };
    user = {
      hostReservePercent = lib.mkOption {
        type = lib.types.ints.between 1 99;
        default = 20;
        description = ''
          物理 memory のうち user.slice の外へ残す割合。kernel、WSL の init と WSLg、systemd、
          Docker daemon と基盤 service がこの残りで動く。user.slice の MemoryMax は 100 からこの値を引いた値になる。
        '';
      };
      swapMaxPercent = lib.mkOption {
        type = lib.types.ints.between 1 100;
        default = 50;
        description = "user.slice 全体の MemorySwapMax。swap 総量ではなく物理 memory に対する割合。";
      };
    };
    agents = {
      # 2026-11-26 の計測では、agents.slice の page cache が上限（当時 70%）で回収され続け、上限到達の回収は毎分約680回、
      # 回収した file page の読み直しは約5.6時間で 65 GiB 相当だった。host 全体の cache 27 GiB のうち 25 GiB は active で、
      # 物理 memory の残りの大半を cache が占めていたため、上限を上げて cache の置き場を広げる。
      # anon の暴走は user.slice の上限、swap の上限、systemd-oomd が止める
      memoryMaxPercent = lib.mkOption {
        type = lib.types.ints.between 1 99;
        default = 78;
        description = "agents.slice の MemoryMax を物理 RAM の百分率で指定する。";
      };
      # 11-01 の凍結は agent の作業が swap へ溢れ続けた thrash だった。swap の上限を低く置き、
      # 溢れた cgroup が swap で粘らずに MemoryMax の OOM と systemd-oomd で止まるようにする
      memorySwapMaxPercent = lib.mkOption {
        type = lib.types.ints.between 0 100;
        default = 25;
        description = "agents.slice の MemorySwapMax を物理 RAM の百分率で指定する。";
      };
      cpuWeight = lib.mkOption {
        type = lib.types.ints.between 1 10000;
        default = 50;
        description = "agents.slice の CPUWeight。同じ user manager の他の slice の既定 100 より低くする。";
      };
    };
    # 分析（mutation、全量の回帰、長い探索）が使う memory の上限。2026-12-04 に並列の agent が動く間、
    # agents.slice の memory pressure は full avg10 で約 29%、swap は上限 11.8 GiB に対し 10.7 GiB で、競合は CPU より memory だった。
    # 分析は遅れてよいので、agents.slice にだけ置かない MemoryHigh で分析自身の超過を回収させ、MemoryMax で分析の暴走の OOM を分析の中に閉じる。
    # 親（agents.slice）の上限に先に届いたときの回収と oomd の選択は分析と受入を区別しないので、受入を守る保証ではない
    analysis = {
      memoryHighPercent = lib.mkOption {
        type = lib.types.ints.between 1 99;
        default = 25;
        description = "agents-analysis.slice の MemoryHigh を物理 RAM の百分率で指定する。超えた分析は回収のために待たされる。";
      };
      memoryMaxPercent = lib.mkOption {
        type = lib.types.ints.between 1 99;
        default = 40;
        description = "agents-analysis.slice の MemoryMax を物理 RAM の百分率で指定する。超えると分析の中で OOM になる。";
      };
    };
    # Chromium が自ら app.slice へ作る scope の分だけ agents.slice より広く取る
    userManager.memoryMaxPercent = lib.mkOption {
      type = lib.types.ints.between 1 99;
      default = 80;
      description = "user manager 全体の MemoryMax を物理 RAM の百分率で指定する。";
    };
    supportSlice = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      # 名前を変えると nix-daemon と docker の unit が変わり、switch が動いている build と container を止める
      default = "user-workload.slice";
      description = "user.slice の上限の中で動かす root 所有の開発支援 service（nix-daemon、backend container）の slice。";
    };
  };

  config = {
    assertions = [
      {
        assertion = cfg.agents.memoryMaxPercent < cfg.userManager.memoryMaxPercent;
        message = "The user manager's MemoryMax must enclose agents.slice";
      }
      {
        assertion =
          cfg.analysis.memoryHighPercent < cfg.analysis.memoryMaxPercent
          && cfg.analysis.memoryMaxPercent < cfg.agents.memoryMaxPercent;
        message = "agents-analysis.slice must throttle before its MemoryMax and stay inside agents.slice";
      }
    ];

    boot.kernel.sysctl = virtualMemorySysctl;

    # user session と開発支援 service の共通の上限。kernel と WSL の基盤の分を外に残す。
    # 作業と受入を担う層には MemoryHigh を置かない（遅れてよい分析の slice だけに置く）。2026-11-26 の実測で user.slice は起動後約23時間に high を 3,414,763 回、
    # user@1000 は 2,358,221 回、agents.slice は 2,285,613 回超え、agents.slice の memory PSI は full avg60 ≈ 11 % だった。
    # 超えた分の大半は回収できる page cache で、high は超過量に応じて process を待たせる。
    # 予備を残す役目は MemoryMax が持ち、到達時は cache から回収し、回収できなければその層の中で OOM になる
    # root 所有の user.slice の pressure で候補を選ぶとき、oomd は UID 1000 の cgroup の ManagedOOMPreference を読まない（systemd.resource-control(5)）。
    # 2026-12-17 に oomd は user.slice の pressure（86%）で、avoid を付けた session の scope（4.3 GiB）を会話ごと止めた。
    # user.slice は見張らず、avoid を読める user manager の配下の slice の見張りに任せる。user.slice の溢れは MemoryMax の OOM が止め、
    # kernel は choom -n 500 の heavy-run の走行を先に選ぶ。root 所有の開発支援 service は自分の slice で見張る
    systemd.slices.user.sliceConfig = {
      MemoryMax = percent userMemoryMaxPercent;
      MemorySwapMax = percent cfg.user.swapMaxPercent;
      ManagedOOMMemoryPressure = lib.mkForce "auto";
    };
    systemd.slices.${lib.removeSuffix ".slice" cfg.supportSlice} = {
      description = "Root-owned development support inside the user slice";
      sliceConfig = {
        ManagedOOMMemoryPressure = "kill";
        ManagedOOMMemoryPressureLimit = "80%";
      };
    };

    # Chromium が自ら app.slice へ作る scope による agents.slice の迂回
    systemd.services."user@".serviceConfig.MemoryMax = percent cfg.userManager.memoryMaxPercent;

    # omp の wrapper が session ごとの scope をこの slice の直下へ置く。
    # 防ぎたい 2026-11-01 の凍結は anon と swap の thrash で、それは MemoryMax の上限、小さい swap の上限、
    # systemd-oomd の kill が、待たせずに止める
    systemd.user.slices.agents = {
      description = "Agent session の資源上限";
      sliceConfig = {
        MemoryMax = percent cfg.agents.memoryMaxPercent;
        MemorySwapMax = percent cfg.agents.memorySwapMaxPercent;
        CPUWeight = cfg.agents.cpuWeight;
        # pressure が続く scope と、swap が尽きかけたときに最も swap を使う scope を止める
        ManagedOOMMemoryPressure = "kill";
        ManagedOOMSwap = "kill";
      };
    };

    # 受入を待たせない分析（mutation、全量の回帰、長い探索）の置き場。入場の待ちは置かず、CPU が空いたときだけ使わせる。
    # 2026-12-04 の試作（CPU 4 コアに固定、時間に依存するテスト 48 件）で、並走する分析が通常の重みなら受入は 2.4〜3.2 倍遅れて 47 件落ち、
    # idle なら分析なしと同じ時間で 0 件だった。I/O の重みは置かない。開発の disk は scheduler が none で io.cost も無く、効かない。
    # memory は上の analysis の上限で、受入より先に分析を絞る
    systemd.user.slices.agents-analysis = {
      description = "受入を待たせない分析";
      sliceConfig = {
        CPUWeight = "idle";
        MemoryHigh = percent cfg.analysis.memoryHighPercent;
        MemoryMax = percent cfg.analysis.memoryMaxPercent;
      };
    };

    # pressure が続く cgroup を kernel の OOM より先に止め、host の凍結を避ける
    systemd.oomd = {
      enable = true;
      enableUserSlices = true;
    };

    # enableUserSlices の drop-in は user manager の全ての slice に置かれ、user manager の根（-.slice、cgroup は user@UID.service）も見張る。
    # 根の候補には user manager 本体の init.scope が入り、avoid の無い候補が他に無ければ oomd はそれを選ぶ。
    # 2026-12-22 に user@1000.service の pressure 98.8% で init.scope（4.7 MiB）が選ばれ、user manager と全 session が止まった。
    # 根は見張らず、agents.slice と app.slice ほか配下の slice の見張りと、user manager の MemoryMax の OOM に任せる。
    # 同じ名前の drop-in は種類（slice.d）より unit（-.slice.d）のものが優先する
    systemd.user.units."-.slice" = {
      overrideStrategy = "asDropin";
      text = ''
        [Slice]
        ManagedOOMMemoryPressure=auto
      '';
    };

    # orca の daemon は自分で app.slice に scope を作り、全 terminal の pty を持つ。app.slice は oomd が pressure を見る。
    # 2026-12-14 に --slice の無い受入（8.7 GiB）が app.slice の pressure を 80% 超えに保ち、oomd が pgscan の最も多い daemon（148 MiB）を選んで
    # orca の全 terminal と、そこから起動した全 session が止まった。daemon は重い走行を持たないので、同じ slice の他の候補を先に選ばせる。
    # 名前の接頭辞の drop-in は daemon が起動ごとに変える scope 名にも効く
    systemd.user.units."orca-daemon-.scope" = {
      overrideStrategy = "asDropin";
      text = ''
        [Scope]
        ManagedOOMPreference=avoid
      '';
    };

    # zram-generator は WSL を container と判定して unit 生成を省略するため、
    # 設定と device setup は再利用し、lifecycle だけを専用 service で接続する
    zramSwap.enable = false;
    services.zram-generator = {
      enable = true;
      settings.zram0 = {
        compression-algorithm = zram.algorithm;
        swap-priority = zram.priority;
        zram-size = "${toString cfg.zramMemoryPercent} / 100 * ram";
      };
    };
    systemd.services.dotfiles-zram-swap = {
      description = "Create compressed swap on /dev/zram0 under WSL";
      wantedBy = [ "swap.target" ];
      before = [
        "swap.target"
        "shutdown.target"
      ];
      conflicts = [ "shutdown.target" ];
      restartIfChanged = false;
      unitConfig.DefaultDependencies = false;
      path = [ pkgs.util-linux ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = zramSetup;
        ExecStopPost = zramTeardown;
      };
    };
  };
}
