{
  pkgs,
  lib,
  docker,
  hindsightVersion,
  localReranker,
}:

let
  # イメージの CPython 3.11、PyTorch 2.13.0 に合わせ、CPU 版と共通の依存はイメージから使う。
  # PyPI の torch と、Linux x86_64 用の依存のうち cuda-*、nvidia-*、triton を展開する。
  wheels = map pkgs.fetchurl (lib.importJSON ./cuda-wheels.json);
  cuda = pkgs.runCommandLocal "hindsight-torch-cu130" { nativeBuildInputs = [ pkgs.unzip ]; } ''
    mkdir "$out"
    for wheel in ${lib.escapeShellArgs wheels}; do
      unzip -q "$wheel" -d "$out"
    done
  '';

  # イメージと同じ版の API から、GPU を使うときだけ差し替える二つのファイルを取り出す。
  api = pkgs.fetchurl {
    url = "https://files.pythonhosted.org/packages/90/06/bcc92ca1d40c646962b7afcf026cc9f61c7487b044a4e7e3eeb3a750a7c6/hindsight_api_slim-${hindsightVersion}-py3-none-any.whl";
    hash = "sha256-G5axczqQ2wM3TOmXqByuvNvRG0F4+bLZXNx9ivKM5Lk=";
  };
  engine = pkgs.runCommandLocal "hindsight-reranking-${hindsightVersion}" { } ''
    ${lib.getExe pkgs.unzip} -j ${api} hindsight_api/engine/{cross_encoder,local_device}.py -d "$out"

    # MultiCrossEncoder は時間切れでも次のモデルで最初から採点する。済んだ分はそのまま返す。
    last='raise RuntimeError(f"returned {len(scores)} scores for {len(pairs)} pairs")'
    substituteInPlace "$out/cross_encoder.py" --replace-fail "$last" \
      "$last"$'\n            except RerankTimeoutError:\n                raise'

    # 並列の要求ごとに全スレッドを止めて全世代を回収すると、採点後だけで数秒かかる。
    # CUDA でも CPU と同様に Python の自動回収に任せる。GPU のキャッシュは毎回解放する。
    substituteInPlace "$out/local_device.py" --replace-fail \
      'if device_type not in ("cpu", "mlx"):' 'if device_type not in ("cpu", "mlx", "cuda"):'
  '';
  gpuEnv = pkgs.writeText "hindsight-cuda.env" (
    ''
      PYTHONPATH=/opt/hindsight/cuda
      LD_LIBRARY_PATH=/usr/lib/wsl/lib
      NVIDIA_TF32_OVERRIDE=0
      CUDA_MODULE_LOADING=LAZY
      PYTORCH_ALLOC_CONF=per_process_memory_fraction:0.125,throw_on_cudamalloc_oom:True
      HINDSIGHT_API_RERANKER_LOCAL_FP16=false
      HINDSIGHT_API_RERANKER_1_LOCAL_FORCE_CPU=true
    ''
    + localReranker "HINDSIGHT_API_RERANKER_1"
  );
in
# この unit の docker run だけに渡す。デバイスを無条件で指定すると、WSL から GPU が
# 見えないときにコンテナ自体が起動できず、CPU での検索も保存もできなくなる。
pkgs.writeShellApplication {
  name = "docker";
  text = ''
    docker=${lib.getExe' docker "docker"}
    if [[ $1 == run && -c /dev/dxg && -r /usr/lib/wsl/lib/libcuda.so.1 ]]; then
      drivers=()
      for file in /usr/lib/wsl/drivers/*/libcuda.so.1.1; do
        [[ -r "$file" ]] || continue
        dir=''${file%/*}
        drivers+=(-v "$dir:$dir:ro")
      done
      if (( ''${#drivers[@]} )); then
        shift
        exec "$docker" run --device=/dev/dxg \
          -v /usr/lib/wsl/lib:/usr/lib/wsl/lib:ro "''${drivers[@]}" \
          -v ${cuda}:/opt/hindsight/cuda:ro \
          -v ${engine}/cross_encoder.py:/app/api/hindsight_api/engine/cross_encoder.py:ro \
          -v ${engine}/local_device.py:/app/api/hindsight_api/engine/local_device.py:ro \
          --env-file ${gpuEnv} -e HINDSIGHT_API_RERANKER_LOCAL_BATCH_SIZE=16 "$@"
      fi
    fi
    exec "$docker" "$@"
  '';
}
