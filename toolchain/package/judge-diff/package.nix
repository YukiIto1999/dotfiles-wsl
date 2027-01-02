{ writers }:

# 同じ変更で手を加えた判定器を差分から拾い出して受入の報告に列挙（architecture-standard の process/checks.md）
# 合否の判定は対象外
# git は toolchain/git が利用者の環境に供給する git を使用
# 一時的な git repository で python3 ./judge_diff_test.py を実行するテスト
writers.writePython3Bin "judge-diff" {
  flakeIgnore = [ "E501" ];
} (builtins.readFile ./judge_diff.py)
