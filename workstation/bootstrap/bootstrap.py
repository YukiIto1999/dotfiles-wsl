"""新しい NixOS-WSL に開発環境のリポジトリをそろえる。"""

import argparse
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys

from repositories import provision


def main(plans: dict, args: list[str]) -> int:
    parser = argparse.ArgumentParser(
        prog="dotfiles-bootstrap",
        description="初回は公開リポジトリだけを取得し、選んだ機体の導入手順を表示します。既存の作業は更新しません。",
        epilog="終了: 0 成功、1 未設定・失敗、2 引数誤り、3 一部取得後の失敗、130 中断。",
    )
    parser.add_argument("host", choices=plans, help="hosts/ にある構成の名前")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument(
        "--check",
        action="store_true",
        help="全リポジトリの配置を通信や書き込みなしで点検",
    )
    mode.add_argument(
        "--finish",
        action="store_true",
        help="初回起動後に残りを取得し、dotfiles-doctor を実行",
    )
    options = parser.parse_args(args)
    plan = plans[options.host]
    if os.geteuid() == 0 or Path.home() != Path(plan["homeDir"]):
        print(
            f"{plan['homeDir']} のユーザーで実行してください。sudo は不要です。",
            file=sys.stderr,
        )
        return 1

    doctor = shutil.which("dotfiles-doctor") if options.finish else None
    if options.finish and (os.uname().nodename != options.host or not doctor):
        print(
            f"{options.host} の世代を起動してから --finish を実行してください。",
            file=sys.stderr,
        )
        return 1

    repositories = plan["public"]
    if options.finish or options.check:
        repositories = repositories | plan["afterLogin"]
    status = provision(repositories, check=options.check)
    if status or options.check:
        return status
    if doctor:
        sys.stdout.flush()
        return subprocess.run([doctor]).returncode

    print(f"\n次に {plan['distroName']} で実行する手順（まだ適用していません）:")
    print(f"cd {shlex.quote(plan['dotfilesDir'])}")
    print("export NIX_CONFIG='experimental-features = nix-command flakes'")
    if plan["profile"] != "public":
        print("# docs/sops-enrollment.md に従い、この PC の鍵を登録してください。")
        print("p=$(nix build --no-link --print-out-paths .#sops-check)")
        if options.host == "personal":
            print("# 登録した host- の後の名前を入力してください。")
            print('read -r -p "Host ID: " host_id')
            key_id = '"${host_id:?}"'
        else:
            key_id = shlex.quote(options.host)
        print(f'sudo "$p/bin/dotfiles-sops-check" --key {key_id}')
        print("# 検査が失敗したら、適用せずに鍵の登録と権限を確認してください。")
    print("nix shell .#git -c git status --short")
    print("# 鍵の登録以外の変更がないことを確認し、適用を承認してから次を実行します。")
    print(
        f"nix shell .#git -c nixos-rebuild boot --sudo --flake {shlex.quote('.#' + options.host)}"
    )
    print(
        "# docs/operations.md に従い、作業を終えた後に対象の WSL を再起動してログインします。"
    )
    if plan["profile"] != "public":
        print(
            "# 鍵の登録差分をコミットし、dotfiles-rebuild と gh auth status で確認します。"
        )
    print(f"dotfiles-bootstrap {shlex.quote(options.host)} --finish")
    return 0


if __name__ == "__main__":
    try:
        with open(sys.argv[1], encoding="utf-8") as source:
            sys.exit(main(json.load(source), sys.argv[2:]))
    except KeyboardInterrupt:
        print(
            "中断しました。取得済みの作業は残ります。同じコマンドで再開できます。",
            file=sys.stderr,
        )
        sys.exit(130)
