"""製作與發布獨立的 macOS 資源包。只收錄執行期檔案，不含程式或訓練資料。"""

import argparse
import base64
import hashlib
import json
import re
import subprocess
import tempfile
from pathlib import Path
from typing import Any

FEED = "mac-models-v1-feed"
PACKAGE = "models.ztpack"
CATALOG = "catalog.json"


def pack(root: Path, output: Path, revision: int, signer: Path, key: Path) -> None:
    if not 1 <= revision <= 999_999_999:
        raise ValueError("資源版本必須是 1 至 999999999 的整數")
    output.mkdir(parents=True, exist_ok=True)
    files = []
    with tempfile.TemporaryDirectory(dir=output) as staging:
        stage = Path(staging)
        with (stage / PACKAGE).open("wb") as stream:
            for name in ("lexicon.bin", "channel.bin", "lm", "lm_chat", "reranker", "v3", "Licenses"):
                source = root / name
                if source.is_symlink() or not source.exists():
                    raise ValueError(source)
                for path in sorted(source.rglob("*")) if source.is_dir() else [source]:
                    if path.is_symlink():
                        raise ValueError(path)
                    relative = path.relative_to(root)
                    if not path.is_file() or any(part.startswith(".") for part in relative.parts):
                        continue
                    # Hash the bytes actually written, including when a source changes during packing.
                    start = stream.tell()
                    digest = hashlib.sha256()
                    with path.open("rb") as file:
                        while block := file.read(1024 * 1024):
                            digest.update(block)
                            stream.write(block)
                    files.append(dict(path=relative.as_posix(), size=stream.tell() - start, sha256=digest.hexdigest()))
        catalog = stage / "catalog.bin"
        catalog.write_bytes(json.dumps(dict(format=1, revision=revision, files=files), sort_keys=True).encode())
        signature = subprocess.check_output([signer, "--ed-key-file", key, "-p", catalog], text=True).strip()
        envelope = dict(payload=base64.b64encode(catalog.read_bytes()).decode(), signature=signature)
        (stage / CATALOG).write_text(json.dumps(envelope) + "\n")
        for name in (PACKAGE, CATALOG):
            (stage / name).replace(output / name)


def gh(*args: str) -> str:
    return subprocess.check_output(["gh", *args], text=True)


def releases() -> dict[str, Any]:
    # Include drafts left by interrupted uploads. A failed read must never be treated as an empty repository.
    pages = json.loads(gh("api", "--paginate", "--slurp", "repos/{owner}/{repo}/releases?per_page=100"))
    return {item["tag_name"]: item for page in pages for item in page if item["tag_name"].startswith("mac-models-")}


def sha256(path: Path) -> str:
    with path.open("rb") as file:
        return "sha256:" + hashlib.file_digest(file, "sha256").hexdigest()


def upload(tag: str, release: dict[str, Any], path: Path, *, replace: bool = False) -> None:
    asset = next((a for a in release["assets"] if a["name"] == path.name), None)
    if asset is not None and asset["state"] == "uploaded":
        digest = asset.get("digest")
        if not digest:
            with tempfile.TemporaryDirectory() as folder:
                gh("release", "download", tag, "--pattern", path.name, "--dir", folder)
                digest = sha256(Path(folder) / path.name)
        if digest == sha256(path):
            return
        if not replace:
            raise ValueError(f"{tag} 的 {path.name} 內容不同，請使用新版本")
    elif not replace and not release["draft"]:
        raise ValueError(f"{tag} 已發布但缺少 {path.name}，請使用新版本")
    # Only the live feed and incomplete draft uploads may be replaced.
    gh("release", "upload", tag, str(path), *(["--clobber"] if asset else []))


def catalog_revision(path: Path) -> int:
    raw = base64.b64decode(json.loads(path.read_bytes())["payload"], validate=True)
    package = json.loads(raw)
    revision = package["revision"]
    if package["format"] != 1 or type(revision) is not int or not 1 <= revision <= 999_999_999:
        raise ValueError("資源清單格式或版本不符")
    return revision


def publish(output: Path, revision: int, commit: str) -> None:
    catalog = output / CATALOG
    if catalog_revision(catalog) != revision or not (output / PACKAGE).is_file():
        raise ValueError("本機資源包或清單版本不符")
    known = releases()
    highest = max(
        (int(tag.removeprefix("mac-models-")) for tag in known if re.fullmatch(r"mac-models-[0-9]+", tag)), default=0
    )
    if revision < highest:
        raise ValueError(f"資源版本必須遞增，目前最高版本為 {highest}")
    tag = f"mac-models-{revision}"
    feed = known.get(FEED, {"assets": []})
    # Even if an older release was removed, never point a live feed at a lower or different same-number build.
    if any(a["name"] == CATALOG and a["state"] == "uploaded" for a in feed["assets"]):
        with tempfile.TemporaryDirectory() as folder:
            gh("release", "download", FEED, "--pattern", CATALOG, "--dir", folder)
            live = Path(folder) / CATALOG
            current = catalog_revision(live)
            if current > revision or (current == revision and sha256(live) != sha256(catalog)):
                raise ValueError("更新清單已有相同或更新的資源版本")
    options = ["--target", commit, "--latest=false", "--prerelease"]
    if tag not in known:
        gh(
            "release",
            "create",
            tag,
            *options,
            "--draft",
            "--title",
            f"macOS 詞庫與模型 {revision}",
            "--notes",
            "在 ZhuyinType 設定的「關於」下載。",
        )
    release = known.get(tag, {"draft": True, "assets": []})
    if release["draft"] and release.get("target_commitish", commit) != commit:
        raise ValueError("同版草稿來自另一個提交，請重跑原工作或使用新版本")
    # Keep the signed catalog with the immutable payload so a retry never pairs two different builds.
    for name in (PACKAGE, CATALOG):
        upload(tag, release, output / name)
    if release["draft"]:
        gh("release", "edit", tag, "--draft=false", "--latest=false", "--prerelease")
    if FEED not in known:
        gh("release", "create", FEED, *options, "--title", "macOS 資源更新清單", "--notes", "供輸入法檢查資源版本。")
    upload(FEED, feed, catalog, replace=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("revision", type=int)
    parser.add_argument("signer", type=Path, nargs="?")
    parser.add_argument("key", type=Path, nargs="?")
    parser.add_argument("--root", type=Path, default=Path("dist/ZhuyinType.app/Contents/Resources"))
    parser.add_argument("--output", type=Path, default=Path("dist/models"))
    parser.add_argument("--publish", metavar="COMMIT")
    args = parser.parse_args()
    if args.publish:
        if args.signer or args.key:
            parser.error("發布時不需要簽章工具或金鑰")
        publish(args.output, args.revision, args.publish)
    elif args.signer and args.key:
        pack(args.root, args.output, args.revision, args.signer, args.key)
    else:
        parser.error("請指定簽章工具與金鑰檔，或使用 --publish")
