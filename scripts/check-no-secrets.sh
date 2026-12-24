#!/usr/bin/env bash
# 凭据检查。
#   默认（本地）: 允许 keys/ 内私钥；只检查 keys/ 以外的私钥、.env，以及 keys/ 的权限与 git 跟踪。
#   --dist      : 分发包检查；任何私钥、.env 或 keys/ 目录都判失败。
set -euo pipefail

ROOT=""
DIST=0
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
HITS=0

fail() { printf '[FAIL] %s\n' "$*"; HITS=1; }
warn() { printf '[WARN] %s\n' "$*"; }

usage() {
  cat <<'EOF'
用法: check-no-secrets.sh [--dist] [目录]
  默认目录为 Skill 根目录。--dist 用于打包/分发前的严格检查。
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --dist) DIST=1; shift ;;
    -h|--help) usage; exit 0 ;;
    -*) echo "未知参数: $1" >&2; usage; exit 2 ;;
    *) [ -z "$ROOT" ] || { echo "多余参数: $1" >&2; exit 2; }; ROOT="$1"; shift ;;
  esac
done

if [ -z "$ROOT" ]; then
  ROOT="$(cd "$(dirname "$0")/.." && pwd)"
else
  [ -d "$ROOT" ] || { echo "目录不存在: $ROOT" >&2; exit 2; }
  ROOT="$(cd "$ROOT" && pwd)"
fi

check_file() {
  local f="$1" rel="$2" name
  name="$(basename "$f")"
  if [ "$name" != ".env.example" ]; then
    case "$name" in
      .env|.env.*) fail "存在 .env: $rel"; return ;;
    esac
  fi
  case "$name" in
    id_*|*.pem|*.key|*.p12|*.pfx|*.jks) fail "存在凭据文件: $rel"; return ;;
  esac
  if [ "$(wc -c < "$f" 2>/dev/null || echo 0)" -le 2097152 ] &&
     grep -IqE -- '-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----' "$f" 2>/dev/null; then
    fail "文件包含私钥: $rel"
  fi
}

if [ "$DIST" -eq 1 ]; then
  while IFS= read -r d; do
    fail "分发包含凭据目录: ${d#"$ROOT"/}"
  done < <(find "$ROOT" -type d \( -name keys -o -name secrets \) -print 2>/dev/null)

  while IFS= read -r f; do
    [ "$f" = "$SELF" ] && continue
    check_file "$f" "${f#"$ROOT"/}"
  done < <(find "$ROOT" -type f -print 2>/dev/null)
else
  while IFS= read -r f; do
    [ "$f" = "$SELF" ] && continue
    check_file "$f" "${f#"$ROOT"/}"
  done < <(find "$ROOT" -path "$ROOT/keys" -prune -o -type f -print 2>/dev/null)

  if [ -d "$ROOT/keys" ]; then
    case "$(uname -s)" in
      MINGW*|MSYS*|CYGWIN*) warn "Windows 下 chmod 不约束 POSIX 权限；建议用 icacls 限制 keys/ 仅当前用户可读" ;;
      *)
        while IFS= read -r k; do
          perm=$(stat -c '%a' "$k" 2>/dev/null || echo 600)
          case "$perm" in
            400|600|700) ;;
            *) warn "权限过宽（$perm）: ${k#"$ROOT"/}，请 chmod 600" ;;
          esac
        done < <(find "$ROOT/keys" -maxdepth 1 -type f ! -name '*.pub' ! -name 'README.md' ! -name 'hosts.conf' -print 2>/dev/null)
        ;;
    esac

    if command -v git >/dev/null 2>&1 && git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
      if [ -n "$(git -C "$ROOT" ls-files -- keys 2>/dev/null)" ]; then
        fail "keys/ 已被 git 跟踪；执行 git rm -r --cached keys"
      fi
    fi
  fi

  if [ ! -f "$ROOT/.gitignore" ] || ! grep -qE '^keys/?$' "$ROOT/.gitignore"; then
    warn ".gitignore 未排除 keys/，私钥有被提交的风险"
  fi
fi

echo
if [ "$HITS" -eq 0 ]; then
  if [ "$DIST" -eq 1 ]; then
    echo "OK: 分发包未发现私钥、.env 或 keys/ 目录"
  else
    echo "OK: keys/ 以外未发现私钥或 .env（keys/ 属用户数据，打包时自动排除）"
  fi
else
  echo "处理建议：私钥只放 keys/，不读取、不回显内容；打包用 scripts/package-skill.py，不要直接压缩整个目录。"
  exit 1
fi
