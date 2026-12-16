{ writers }:

# 受入の報告で、同じ変更の中で変えた判定器を差分から挙げる（architecture-standard の process/checks.md）。合否は決めない。
# git は利用者の環境の git を使う（toolchain/git が供給する）
# テストは python3 ./judge_diff_test.py（一時的な git repository で走らせる）
writers.writePython3Bin "judge-diff" {
  flakeIgnore = [ "E501" ];
} (builtins.readFile ./judge_diff.py)
