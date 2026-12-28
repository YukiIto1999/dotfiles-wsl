"""固定した SOPS の宣言と暗号文を照合し、必要なときだけホスト鍵で復号を試す。"""

import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys

import yaml


ASSETS = Path("@assets@")
KEY_DIR = Path("/var/lib/sops-nix")
AGE = "@age@/bin/age"
SOPS = "@sops@/bin/sops"
# SOPS の既定の鍵と plugin の探索先。呼び出し元の環境や作業ディレクトリを使わない。
EMPTY = "@empty@"
ENV = {"PATH": EMPTY, "HOME": EMPTY, "XDG_CONFIG_HOME": EMPTY}
HOST_ID = re.compile(r"[a-z0-9](?:[a-z0-9-]*[a-z0-9])?")
USAGE = """usage: dotfiles-sops-check --policy
       dotfiles-sops-check --key [HOST_ID]

  --policy         同梱の .sops.yaml と secrets.json の recipient を照合する。復号しない。
  --key [HOST_ID]  さらに /var/lib/sops-nix/key.txt の所有者、権限、登録先と復号を検査する。
                   root で実行する。HOST_ID を省くと登録済みのどの host key でもよい。

終了ステータス: 0 合格、1 検査失敗、2 使い方の誤り"""


class Invalid(Exception):
    """鍵や入力を含めず、そのまま表示できる診断だけを渡す。"""


def unique_mapping(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise Invalid("同じ mapping に重複したキーがあります")
        result[key] = value
    return result


class PolicyLoader(yaml.SafeLoader):
    # 通常の load は alias を展開し、同じ文字列の直書きと区別できなくなる。
    def compose_node(self, parent, index):
        event = self.peek_event()
        if isinstance(event, yaml.AliasEvent):
            if event.anchor not in self.anchors:
                raise Invalid(".sops.yaml に未定義の alias があります")
            self.get_event()
            return yaml.ScalarNode("alias", event.anchor)
        if event.tag or (event.anchor and not isinstance(event, yaml.ScalarEvent)):
            raise Invalid(".sops.yaml の明示的なタグや配列・辞書の anchor は使えません")
        node = super().compose_node(parent, index)
        if event.anchor:
            node.tag = "anchor"
            node.anchor = event.anchor
        return node

    def construct_mapping(self, node, deep=False):
        pairs = []
        for key, value in node.value:
            if key.tag != "tag:yaml.org,2002:str":
                raise Invalid(".sops.yaml の mapping のキーは文字列にしてください")
            pairs.append((key.value, self.construct_object(value, deep=deep)))
        return unique_mapping(pairs)


PolicyLoader.add_constructor("alias", lambda _, node: (node.value,))
PolicyLoader.add_constructor("anchor", lambda _, node: (node.anchor, node.value))


def run(args, reason, *, env=ENV, stdout=subprocess.DEVNULL, pass_fds=()):
    # ツールの診断には入力の断片が含まれ得る。復号結果も取り込まない。
    result = subprocess.run(args, env=env, cwd=EMPTY, pass_fds=pass_fds,
                            stdin=subprocess.DEVNULL, stdout=stdout, stderr=subprocess.DEVNULL)
    if result.returncode:
        raise Invalid(reason)
    return result.stdout


def recipients(policy):
    declarations = policy.get("keys") if isinstance(policy, dict) else None
    if not isinstance(declarations, list) or not all(isinstance(d, tuple) and len(d) == 2 for d in declarations):
        raise Invalid(".sops.yaml の keys には anchor 付きの公開鍵を並べてください")
    keys = unique_mapping(declarations)
    if "recovery" not in keys or len(keys) < 2 or any(
        name != "recovery" and not (name.startswith("host-") and HOST_ID.fullmatch(name[5:])) for name in keys
    ):
        raise Invalid("recovery 一つと host-<host-id> 一つ以上を登録してください")
    if len(set(keys.values())) != len(keys) or not all(re.fullmatch("age1[a-z0-9]{58}", key) for key in keys.values()):
        raise Invalid("age の公開鍵に重複または形式の誤りがあります")
    # alias の順序だけは問わない。それ以外の規則や別の鍵グループは許さない。
    try:
        aliases = policy["creation_rules"][0]["key_groups"][0]["age"]
    except (KeyError, IndexError, TypeError):
        raise Invalid("creation_rules の key_groups に age がありません") from None
    rule = {"path_regex": r"^secrets\.json$", "key_groups": [{"age": aliases}]}
    if policy != {"keys": declarations, "creation_rules": [rule]}:
        raise Invalid(r"creation_rules は ^secrets\.json$ に対する age の規則一つだけにしてください")
    if (not isinstance(aliases, list) or not all(isinstance(ref, tuple) for ref in aliases)
            or sorted(aliases) != sorted((name,) for name in keys)):
        raise Invalid("creation_rules から各 anchor を alias で一度ずつ参照してください")
    # 形式だけでなく、全公開鍵を age 自身が受理するかを空の入力で確かめる。
    args = [AGE, "--encrypt"]
    for key in keys.values():
        args.extend(["--recipient", key])
    run(args, "age が公開鍵を読み取れません")
    return keys


def check_metadata(document, keys):
    # SOPS 側で大文字小文字を区別せずに読まれても、別の鍵の指定が混ざらないようにする。
    if not isinstance(document, dict) or [key for key in document if key.casefold() == "sops"] != ["sops"]:
        raise Invalid("secrets.json には sops metadata を一つだけ置いてください")
    metadata = document["sops"]
    if not isinstance(metadata, dict) or set(metadata) != {"age", "lastmodified", "mac", "unencrypted_suffix", "version"}:
        raise Invalid("secrets.json の sops metadata は age のみを使ってください")
    if (metadata["unencrypted_suffix"] != "_unencrypted" or not isinstance(metadata["mac"], str)
            or not metadata["mac"].startswith("ENC[AES256_GCM,")
            or not all(isinstance(metadata[field], str) and metadata[field] for field in ("version", "lastmodified"))):
        raise Invalid("secrets.json の暗号化設定または MAC が不正です")
    entries = metadata["age"]
    if not isinstance(entries, list) or not all(
        isinstance(entry, dict) and set(entry) == {"recipient", "enc"}
        and isinstance(entry.get("recipient"), str) and isinstance(entry.get("enc"), str)
        and entry.get("enc").startswith("-----BEGIN AGE ENCRYPTED FILE-----\n")
        and entry.get("enc").rstrip("\n").endswith("-----END AGE ENCRYPTED FILE-----") for entry in entries
    ):
        raise Invalid("secrets.json の sops.age に不正な項目があります")
    if sorted(entry["recipient"] for entry in entries) != sorted(keys.values()):
        raise Invalid("recipient が宣言と一致しません。.sops.yaml と updatekeys の結果を確認してください")


def open_path(path, *, directory=False):
    # 途中のディレクトリを含めて symlink を辿らない。以降の処理にも開いた対象だけを渡す。
    flags = os.O_PATH | os.O_DIRECTORY | os.O_NOFOLLOW
    fd = os.open("/", flags)
    try:
        for part in path.parts[1:-1]:
            child = os.open(part, flags, dir_fd=fd)
            os.close(fd)
            fd = child
        return os.open(path.name, flags if directory else os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
    finally:
        os.close(fd)


def check_policy(assets):
    with os.fdopen(open_path(assets / ".sops.yaml"), "r", encoding="utf-8") as policy:
        keys = recipients(yaml.load(policy, Loader=PolicyLoader))
    with os.fdopen(open_path(assets / "secrets.json"), "r", encoding="utf-8") as store:
        check_metadata(json.load(store, object_pairs_hook=unique_mapping), keys)
    return keys


def check_permissions(info, owner, mode, label):
    if (info.st_uid, info.st_gid) != owner or stat.S_IMODE(info.st_mode) != mode:
        raise Invalid(f"{label} の所有者と権限は {owner[0]}:{owner[1]}、{mode:04o} が必要です")


def check_key(assets, key_dir, dir_owner, key_owner, host, keys):
    directory = open_path(key_dir, directory=True)
    try:
        check_permissions(os.fstat(directory), dir_owner, 0o700, str(key_dir))
        fd = os.open("key.txt", os.O_PATH | os.O_NOFOLLOW, dir_fd=directory)
    finally:
        os.close(directory)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
            raise Invalid("key.txt は他にリンクのない通常ファイルにしてください")
        check_permissions(info, key_owner, 0o400, "key.txt")
        # age-keygen と SOPS に同じ検査済みの inode を渡す。秘密鍵を引数や環境変数に載せない。
        identity = f"/proc/self/fd/{fd}"
        public = run([AGE + "-keygen", "-y", identity], "key.txt を age が読み取れません",
                     stdout=subprocess.PIPE, pass_fds=(fd,)).decode("ascii").splitlines()
        allowed = {v for k, v in keys.items() if k != "recovery" and (host is None or k == "host-" + host)}
        if len(public) != 1 or public[0] not in allowed:
            raise Invalid("key.txt には該当する host key を一つだけ置いてください")
        run([SOPS, "--config", assets / ".sops.yaml", "decrypt", assets / "secrets.json"],
            "host key による復号または MAC の検証に失敗しました",
            env=dict(ENV, SOPS_AGE_KEY_FILE=identity), pass_fds=(fd,))
    finally:
        os.close(fd)


def main(argv, assets=ASSETS, key_dir=KEY_DIR, dir_owner=(0, 0), key_owner=(0, 0)):
    if argv in (["-h"], ["--help"]):
        print(USAGE)
        return 0
    host = argv[1] if len(argv) == 2 else None
    if argv not in (["--policy"], ["--key"]) and not (host and argv[0] == "--key" and HOST_ID.fullmatch(host)):
        print(USAGE, file=sys.stderr)
        return 2
    target = ".sops.yaml または secrets.json"
    try:
        keys = check_policy(assets)
        if argv[0] == "--key":
            target = str(key_dir / "key.txt")
            check_key(assets, key_dir, dir_owner, key_owner, host, keys)
    except Invalid as error:
        print(f"dotfiles-sops-check: {error}", file=sys.stderr)
        return 1
    except (OSError, ValueError, yaml.YAMLError, RecursionError) as error:
        print(f"dotfiles-sops-check: {target} を読み取れません ({type(error).__name__})", file=sys.stderr)
        return 1
    print("dotfiles-sops-check: 検査に合格しました")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
