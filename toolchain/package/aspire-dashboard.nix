{
  writeShellApplication,
  aspireCli,
  coreutils,
  curl,
  git,
  python3,
  util-linux,
}:

# 必要なときだけの前景での起動
# 常駐 service・AppHost・container を持たない構成
writeShellApplication {
  name = "aspire-dashboard";
  runtimeInputs = [
    aspireCli
    coreutils
    curl
    git
    python3
    util-linux
  ];
  text = builtins.readFile ./aspire-dashboard.sh;
}
