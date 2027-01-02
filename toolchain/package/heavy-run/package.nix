{
  writeShellApplication,
  coreutils,
  findutils,
  git,
  gnused,
  systemd,
  util-linux,
}:

# 重い走行を agents.slice か agents-analysis.slice の scope に置く入口
# 使い方は heavy-run.sh 冒頭の注を参照
writeShellApplication {
  name = "heavy-run";
  runtimeInputs = [
    coreutils
    findutils
    git
    gnused
    systemd
    util-linux
  ];
  text = builtins.readFile ./heavy-run.sh;
}
