#!/usr/bin/env python3
"""安全打包 Skill：自动排除 keys/、host-profiles/、dist/，并在写 zip 前扫描私钥与 .env。

用法:
    python3 scripts/package-skill.py [--skill-dir DIR] [--out-dir DIR]

设计约束:
- keys/ 属使用者数据，永不进入分发包；升级包缺少该目录也不会删除本地 keys/。
- references/host-profiles/ 含主机拓扑，默认同样排除。
"""

from __future__ import annotations

import argparse
import re
import sys
import zipfile
from pathlib import Path

EXCLUDE_DIR_NAMES = {"keys", "secrets", "host-profiles", "dist", "__pycache__", ".git", ".idea", ".vscode"}
EXCLUDE_FILE_NAMES = {".DS_Store", "Thumbs.db"}
EXCLUDE_SUFFIXES = {".pyc", ".log"}
SECRET_SUFFIXES = {".pem", ".key", ".p12", ".pfx", ".jks"}
PRIVATE_KEY_RE = re.compile(rb"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----")


def collect(skill_dir: Path) -> list[tuple[Path, Path]]:
    files: list[tuple[Path, Path]] = []
    for path in sorted(skill_dir.rglob("*")):
        if not path.is_file():
            continue
        rel = path.relative_to(skill_dir)
        if any(part in EXCLUDE_DIR_NAMES for part in rel.parts[:-1]):
            continue
        if path.name in EXCLUDE_FILE_NAMES or path.suffix.lower() in EXCLUDE_SUFFIXES:
            continue
        files.append((path, rel))
    return files


def inspect(files: list[tuple[Path, Path]]) -> list[str]:
    problems: list[str] = []
    for path, rel in files:
        name = path.name
        if name != ".env.example":
            if name == ".env" or name.startswith(".env."):
                problems.append(f"分发包含 .env: {rel.as_posix()}")
                continue
        if path.suffix.lower() in SECRET_SUFFIXES or name.startswith("id_"):
            problems.append(f"分发包含凭据文件: {rel.as_posix()}")
            continue
        try:
            head = path.read_bytes()[: 2 * 1024 * 1024]
        except OSError as exc:
            problems.append(f"无法读取 {rel.as_posix()}: {exc}")
            continue
        if PRIVATE_KEY_RE.search(head):
            problems.append(f"文件包含私钥: {rel.as_posix()}")
    return problems


def main() -> int:
    default_skill = Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser(description="安全打包 Skill（排除 keys/ 与主机档案）")
    parser.add_argument("--skill-dir", type=Path, default=default_skill)
    parser.add_argument("--out-dir", type=Path, default=None)
    args = parser.parse_args()

    skill_dir: Path = args.skill_dir.resolve()
    if not (skill_dir / "SKILL.md").is_file():
        print(f"[ERROR] 未找到 SKILL.md: {skill_dir}", file=sys.stderr)
        return 2

    out_dir: Path = (args.out_dir or skill_dir.parent / "dist").resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    out_file = out_dir / f"{skill_dir.name}.zip"

    files = collect(skill_dir)
    problems = inspect(files)
    if problems:
        print("[ERROR] 打包前扫描未通过：", file=sys.stderr)
        for item in problems:
            print(f"  - {item}", file=sys.stderr)
        print("请先用 scripts/setup-key.sh 把密钥归入 keys/，并移除其他凭据。", file=sys.stderr)
        return 1

    if out_file.exists():
        out_file.unlink()

    with zipfile.ZipFile(out_file, "w", zipfile.ZIP_DEFLATED) as zf:
        for path, rel in files:
            arcname = f"{skill_dir.name}/{rel.as_posix()}"
            zf.write(path, arcname)
            if rel.parts[0] == "scripts" and path.suffix in {".sh", ".py"}:
                zf.getinfo(arcname).external_attr = 0o755 << 16
            print(f"  added: {arcname}")

    size_kb = out_file.stat().st_size / 1024
    skipped = sorted(
        {p.name for p in skill_dir.rglob("*") if p.is_dir() and p.name in EXCLUDE_DIR_NAMES}
    )
    print(f"\n[OK] 已生成: {out_file}  ({len(files)} 个文件, {size_kb:.0f} KB)")
    if skipped:
        print(f"[OK] 已排除目录: {', '.join(skipped)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
