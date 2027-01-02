"""OMP の会話記録か解説資料だけを別 PC の同じ位置へ移行"""

import argparse
from contextlib import nullcontext
import hashlib
import io
import json
import os
from pathlib import Path
import stat
import sys
import tarfile
import tempfile


ROOTS = {"sessions": ".omp/agent/sessions", "explainers": "environment/explainers"}
MANIFEST = "dotfiles-migrate-v1.json"
PRIVATE = {
    ".ssh", ".gnupg", ".config", ".omp", ".git", "secrets", "sops", "sops-nix",
    "auth.json", "credentials", "credentials.json", "config.yml", "managed.yml",
    "machine-id", "key.txt", "keys.txt", "id_rsa", "id_ed25519",
}


def real_directory(path: Path) -> None:
    if path.resolve(strict=True) != path.absolute() or not path.is_dir():
        raise ValueError(f"リンクを通らないディレクトリを指定してください: {path}")


def check_path(kind: str, path: Path) -> None:
    if path.is_absolute() or not path.parts or ".." in path.parts:
        raise ValueError(f"不正な相対パスです: {path!r}")
    if kind == "sessions" and (len(path.parts) < 2 or path.suffix != ".jsonl"):
        raise ValueError(f"会話記録のパスではありません: {path}")
    for part in path.parts:
        name = part.lower()
        if (name in PRIVATE or name.startswith((".env", "agent.db", "ssh_host_"))
                or name.endswith((".key", ".pem", ".age", ".token", ".p12"))):
            raise ValueError(f"設定や認証情報を含む可能性があるため移せません: {path}")


def snapshot(root: Path, kind: str, omit_links: bool):
    real_directory(root)
    if root.stat().st_uid != os.geteuid():
        raise ValueError(f"所有者が違います: {root}")
    files, omitted = {}, []

    def visit(directory: Path):
        for item in sorted(directory.iterdir()):
            path = item.relative_to(root)
            info = item.lstat()
            if stat.S_ISLNK(info.st_mode):
                if not omit_links:
                    raise ValueError(f"リンクは移せません: {path}（除外するには --omit-unsafe-links）")
                omitted.append(path)
                continue
            if info.st_uid != os.geteuid():
                raise ValueError(f"所有者が違います: {path}")
            if stat.S_ISDIR(info.st_mode):
                # 走査対象を project 直下のディレクトリと会話記録と同名のサブエージェント用ディレクトリに限定
                if (kind == "explainers" or directory == root
                        or item.with_name(item.name + ".jsonl").is_file(follow_symlinks=False)):
                    visit(item)
            elif not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
                raise ValueError(f"特殊ファイルやハードリンクは移せません: {path}")
            elif kind == "explainers" or item.suffix == ".jsonl":
                check_path(kind, path)
                files[path] = info

    visit(root)
    if not files:
        raise ValueError(f"移せるファイルがありません: {root}")
    return files, omitted


def fingerprint(info):
    return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns


def digest(stream, path: Path, kind: str, output=None) -> str:
    checksum = hashlib.sha256()
    header = False
    chunks = stream if kind == "sessions" else iter(lambda: stream.read(1024 * 1024), b"")
    for data in chunks:
        if kind == "sessions":
            try:
                entry = json.loads(data)
            except ValueError:
                raise ValueError(f"会話記録の JSON が壊れています: {path}") from None
            if not isinstance(entry, dict) or not isinstance(entry.get("type"), str):
                raise ValueError(f"会話記録の形式が違います: {path}")
            if entry["type"] == "session" and entry.get("id"):
                header = True
        checksum.update(data)
        if output is not None:
            output.write(data)
    if kind == "sessions" and not header:
        raise ValueError(f"会話記録のヘッダーがありません: {path}")
    return checksum.hexdigest()


def manifest(kind, records) -> bytes:
    # 途中までの tar を完全な移行元とみなさないために最終項目を必須化
    return json.dumps([kind, records], separators=(",", ":")).encode()


def write_files(root: Path, kind: str, omit_links: bool, archive):
    files, omitted = snapshot(root, kind, omit_links)
    records = []
    changed = "書き出し中に元が変わりました。書き込みを止めて再実行してください。"
    for path, info in files.items():
        with os.fdopen(os.open(root / path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as source:
            if fingerprint(os.fstat(source.fileno())) != fingerprint(info):
                raise ValueError(changed)
            checksum = digest(source, path, kind)
            if archive is not None:
                source.seek(0)
                member = tarfile.TarInfo(f"{kind}/{path}")
                member.size = info.st_size
                member.mtime = int(info.st_mtime)
                member.mode = 0o600
                archive.addfile(member, source)
            records.append([str(path), info.st_size, int(info.st_mtime), checksum])
    if archive is not None:
        after, skipped = snapshot(root, kind, omit_links)
        if (omitted != skipped or files.keys() != after.keys()
                or any(fingerprint(info) != fingerprint(after[path]) for path, info in files.items())):
            raise ValueError(changed)
        data = manifest(kind, records)
        member = tarfile.TarInfo(MANIFEST)
        member.size = len(data)
        archive.addfile(member, io.BytesIO(data))
    for path in omitted:
        print(f"リンクを除外: {path}")
    return records


def export(root, options):
    bundle = options.bundle
    if os.path.lexists(bundle):
        raise ValueError(f"上書きしません。別の名前を指定してください: {bundle}")
    if bundle.absolute().is_relative_to(root):
        raise ValueError("移行元の外に書き出してください。")
    if not options.apply:
        return write_files(root, options.kind, options.omit_unsafe_links, None)
    # 同じ媒体上で一時ファイルを完成させてから既存の名前を置き換えずに公開
    with tempfile.NamedTemporaryFile(dir=bundle.parent) as output:
        with tarfile.open(fileobj=output, mode="w:") as archive:
            records = write_files(root, options.kind, options.omit_unsafe_links, archive)
        output.flush()
        os.fsync(output.fileno())
        os.link(output.name, bundle)
    return records


def read_files(archive, kind: str, staging: Path | None):
    records, names, directories = [], set(), set()
    for member in archive:
        if (member.type != tarfile.REGTYPE or member.issparse() or member.size < 0
                or not isinstance(member.mtime, int)):
            raise ValueError("通常ファイルだけを取り込めます。")
        stream = archive.extractfile(member)
        if stream is None:
            raise ValueError("tar の項目を読めません。")
        with stream:
            if member.name == MANIFEST:
                expected = manifest(kind, records)
                if not records or member.size != len(expected) or stream.read() != expected:
                    raise ValueError("ファイルの一覧または SHA-256 が一致しません。")
                if kind == "sessions" and any(
                    len(folder.parts) > 1 and folder.with_name(folder.name + ".jsonl") not in names
                    for folder in directories
                ):
                    raise ValueError("親の会話記録がありません。")
                # tarfile が書いた終端とブロック境界までの詰め物も確認
                archive.fileobj.seek(archive.offset)
                padding = 1024 + (-(archive.offset + 1024) % tarfile.RECORDSIZE)
                if archive.fileobj.read(padding + 1) != bytes(padding):
                    raise ValueError("tar の終端が壊れています。")
                return records
            path = Path(member.name.removeprefix(kind + "/"))
            check_path(kind, path)
            if (member.name != f"{kind}/{path}" or path in names or path in directories
                    or any(parent in names for parent in path.parents)):
                raise ValueError(f"対象が違うか、項目が重複しています: {member.name!r}")
            names.add(path)
            directories.update(path.parents)
            # 専用の空ディレクトリに通常ファイルを新規作成
            # tar のリンク・権限・所有者は不使用
            if staging is None:
                checksum = digest(stream, path, kind)
            else:
                target = staging / path
                target.parent.mkdir(parents=True, exist_ok=True)
                with target.open("xb") as output:
                    checksum = digest(stream, path, kind, output)
                os.utime(target, (member.mtime, member.mtime))
            records.append([str(path), member.size, member.mtime, checksum])
    raise ValueError("一覧がありません。転送が途中で切れた可能性があります。")


def require_empty(root: Path):
    real_directory(root.parent)
    if os.path.lexists(root):
        real_directory(root)
        if root.stat().st_uid != os.geteuid() or any(root.iterdir()):
            raise ValueError(f"取り込み先は自分の空のディレクトリか、未作成の場所に限ります: {root}")


def restore(root, options):
    require_empty(root)
    if not stat.S_ISREG(options.bundle.lstat().st_mode):
        raise ValueError("リンクではなく通常の tar ファイルを指定してください。")
    temporary = tempfile.TemporaryDirectory(dir=root.parent) if options.apply else nullcontext()
    with temporary as directory:
        staging = Path(directory) if directory else None
        with tarfile.open(options.bundle, mode="r:") as archive:
            records = read_files(archive, options.kind, staging)
        if staging is not None:
            require_empty(root)
            staging.rename(root)
    return records


def main():
    parser = argparse.ArgumentParser(
        prog="dotfiles-migrate",
        description="会話記録か解説資料を暗号化済みの媒体で移します。既定は検証のみです。",
        epilog="終了: 0 成功、1 拒否・失敗、2 引数誤り、130 中断。",
    )
    commands = parser.add_subparsers(dest="command", required=True)
    for name, description in (("export", "新しい tar に書き出す"), ("import", "空の場所に取り込む")):
        command = commands.add_parser(name, help=description, allow_abbrev=False)
        command.add_argument("kind", choices=ROOTS, help="sessions: ~/.omp/agent/sessions、explainers: ~/environment/explainers")
        command.add_argument("bundle", type=Path, help="暗号化済みの媒体上の tar ファイル")
        command.add_argument("--apply", action="store_true", help="検証だけでなく実行する")
        if name == "export":
            command.add_argument("--omit-unsafe-links", action="store_true", help="シンボリックリンクをすべて除外する")
    options = parser.parse_args()
    if os.geteuid() == 0:
        raise ValueError("sudo を使わず、移行するユーザーで実行してください。")
    os.umask(0o077)
    real_directory(options.bundle.parent)
    root = Path.home() / ROOTS[options.kind]
    if options.command == "export":
        records = export(root, options)
        source, destination = root, options.bundle
    else:
        records = restore(root, options)
        source, destination = options.bundle, root
    action = "完了" if options.apply else "検証のみ（実行には --apply が必要です）"
    print(f"{action}: {source} → {destination}、{len(records)} ファイル、{sum(r[1] for r in records)} バイト")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, tarfile.TarError, OverflowError, RecursionError) as error:
        print(f"移行できません: {error}", file=sys.stderr)
        sys.exit(1)
    except KeyboardInterrupt:
        print("中断しました。再実行の前に移行先を確認してください。", file=sys.stderr)
        sys.exit(130)
