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
  orcaScope = {
    overrideStrategy = "asDropin";
    text = ''
      [Scope]
      ManagedOOMPreference=avoid
      OOMPolicy=continue
    '';
  };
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
      # 物理 memory の残りの大半を cache が占めていたため上限を引き上げて cache の置き場を拡大
      # 2026-11-26 の計測では agents.slice の page cache が上限（当時 70%）で回収され続ける状態
      # 上限到達による回収は毎分約680回
      # 回収した file page の読み直しは約5.6時間で 65 GiB 相当
      # host 全体の cache 27 GiB のうち active は 25 GiB
      # anon の暴走を止めるのは user.slice の上限と swap の上限と systemd-oomd
      memoryMaxPercent = lib.mkOption {
        type = lib.types.ints.between 1 99;
        default = 78;
        description = "agents.slice の MemoryMax を物理 RAM の百分率で指定する。";
      };
      # 溢れた cgroup が swap で粘らずに MemoryMax の OOM と systemd-oomd で止まるように swap の上限を低く設定
      # 11-01 の凍結の原因は agent の作業が swap へ溢れ続けた thrash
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
    # 分析（mutation・全量の回帰・長い探索）が使う memory の上限
    # 2026-12-04 に agent が並列で動いていた間に CPU より競合が激しかった memory
    # agents.slice の memory pressure は full avg10 で約 29%
    # swap の使用量は上限 11.8 GiB に対して 10.7 GiB
    # 分析は遅れてよいため MemoryHigh を agents.slice だけでなく分析にも設定して分析自身の超過分を回収
    # 分析の暴走で起きる OOM を分析内にとどめる MemoryMax
    # 親（agents.slice）の上限に先に達すると回収も oomd の候補選びも分析と受入を区別しないため受入の保護は保証外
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
    # Chromium が自ら app.slice に作る scope の分だけ上限を agents.slice より高く設定
    userManager.memoryMaxPercent = lib.mkOption {
      type = lib.types.ints.between 1 99;
      default = 80;
      description = "user manager 全体の MemoryMax を物理 RAM の百分率で指定する。";
    };
    supportSlice = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      # 名前を変えると nix-daemon と docker の unit が変わるため switch が実行中の build と container を停止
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

    # user session と開発支援 service の共通の上限
    # kernel と WSL の基盤の分は上限の外に確保
    # 作業と受入を担う層には MemoryHigh を置かず遅れてよい分析の slice にだけ設定
    # high の超過回数の実測（2026-11-26 に起動後約23時間）
    # user.slice は 3,414,763 回
    # user@1000 は 2,358,221 回
    # agents.slice は 2,285,613 回
    # agents.slice の memory PSI は full avg60 ≈ 11 %
    # 超過分の大半は回収できる page cache
    # high は超過量に応じて process を待たせる上限
    # 予備を残す役目は MemoryMax が担当
    # MemoryMax に達したら cache から回収し回収できなければその層の中で OOM
    # root 所有の user.slice の pressure で候補を選ぶとき oomd は UID 1000 の cgroup の ManagedOOMPreference を無視（systemd.resource-control(5)）
    # 2026-12-17 に oomd が user.slice の pressure（86%）で avoid 付きの session の scope（4.3 GiB）を会話ごと停止
    # user.slice は見張らず avoid を読める user manager の配下の slice で監視
    # user.slice の溢れは MemoryMax の OOM で停止
    # そのとき kernel が先に選ぶのは choom -n 500 の heavy-run の走行
    # root 所有の開発支援 service は自分の slice で監視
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

    # omp の wrapper がこの slice の直下に置く session ごとの scope
    # 2026-11-01 に anon と swap の thrash で起きた凍結の再発防止
    # MemoryMax の上限と低く設定した swap の上限と systemd-oomd の kill で待たせずに停止
    systemd.user.slices.agents = {
      description = "Agent session の資源上限";
      sliceConfig = {
        MemoryMax = percent cfg.agents.memoryMaxPercent;
        MemorySwapMax = percent cfg.agents.memorySwapMaxPercent;
        CPUWeight = cfg.agents.cpuWeight;
        # pressure が続く scope の停止
        # swap が尽きかけたときは最も swap を使う scope の停止
        ManagedOOMMemoryPressure = "kill";
        ManagedOOMSwap = "kill";
      };
    };

    # 受入を待たせない分析（mutation・全量の回帰・長い探索）の置き場
    # 分析の入場待ちなし
    # 分析による CPU の使用は空きがあるときに限定
    # 2026-12-04 の試作では CPU を 4 コアに固定して時間に依存するテスト 48 件を実行
    # 並走する分析が通常の重みなら受入に 2.4〜3.2 倍の時間がかかり 47 件が失敗
    # idle なら受入にかかる時間は分析なしと同じで失敗は 0 件
    # user manager に io の制御が委譲されておらず I/O の重みが効かないため設定を省略
    # 上の analysis で定めた memory の上限で受入より先に分析を制限
    systemd.user.slices.agents-analysis = {
      description = "受入を待たせない分析";
      sliceConfig = {
        CPUWeight = "idle";
        MemoryHigh = percent cfg.analysis.memoryHighPercent;
        MemoryMax = percent cfg.analysis.memoryMaxPercent;
      };
    };

    # host の凍結を避けるために pressure が続く cgroup を kernel の OOM より先に停止
    systemd.oomd = {
      enable = true;
      enableUserSlices = true;
    };

    # user manager の全ての slice に置かれる enableUserSlices の drop-in
    # user manager の根（-.slice で cgroup は user@UID.service）も監視対象
    # 根の監視で停止候補に入る user manager 本体の init.scope
    # avoid の付いていない候補がほかになければ oomd はこの候補を選択
    # 2026-12-22 に user@1000.service の pressure 98.8% で init.scope（4.7 MiB）が選ばれたため user manager と全 session が停止
    # 根は監視せず agents.slice や app.slice など配下の slice を監視
    # user manager の上限超過には MemoryMax の OOM で対処
    # 同名の drop-in では種類（slice.d）より unit（-.slice.d）を優先
    systemd.user.units."-.slice" = {
      overrideStrategy = "asDropin";
      text = ''
        [Slice]
        ManagedOOMMemoryPressure=auto
      '';
    };

    # 2026-12-14 に app.slice の圧迫で oomd が Orca の daemon を選んだため全端末が停止
    # 端末を別プロセスが持つ構成でも起動ごとに変わる scope 名の接頭辞で両者を識別して停止を後回し
    # kernel の OOM で子が一つ強制終了されても systemd の既定（stop）とは異なり両者まとめての停止は回避
    systemd.user.units."orca-daemon-.scope" = orcaScope;
    systemd.user.units."orca-terminal-host-.scope" = orcaScope;

    # zram-generator が WSL を container と判定して unit の生成を省くため専用 service で lifecycle だけを接続
    # 設定と device setup は再利用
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
