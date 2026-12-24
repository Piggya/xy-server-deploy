#!/usr/bin/env bash
# 把用户提供的私钥纳入 keys/，登记 hosts.conf，可选写 ~/.ssh/config 并做连接测试。
# 脚本只做格式校验，绝不回显或输出私钥内容；AI 使用方只应传路径，不得读取内容。
set -euo pipefail

SKILL_DIR="$(cd "$(dirname "$0")/.." && pwd)"
KEYS_DIR="$SKILL_DIR/keys"

ALIAS=""
HOST=""
LOGIN_USER=""
KEYFILE=""
PORT=22
SRC=""
WRITE_SSH=0
DO_TEST=0
FORCE=0
LIST=0

die()  { printf '[ERROR] %s\n' "$*" >&2; exit 1; }
warn() { printf '[WARN]  %s\n' "$*" >&2; }
ok()   { printf '[OK]    %s\n' "$*"; }

usage() {
  cat <<'EOF'
用法:
  setup-key.sh --alias <别名> --host <IP或域名> --user <登录用户> --key <密钥文件名> [选项]
  setup-key.sh --list

选项:
  --import <私钥路径>   复制进 keys/（同名已存在时不覆盖，除非 --force）
  --port <端口>         SSH 端口，默认 22
  --write-ssh-config    写入或更新 ~/.ssh/config 别名（先备份原文件）
  --test                执行一次非交互连接测试（BatchMode，超时 10s）
  --force               覆盖同名密钥或已登记且参数不同的别名
  --list                列出 hosts.conf 已登记主机
  -h, --help

示例:
  setup-key.sh --alias panel-server --host 203.0.113.10 --user root \
    --key panel-server_ed25519 --import ~/Downloads/id_ed25519 \
    --write-ssh-config --test
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --alias) ALIAS="${2:-}"; shift 2 ;;
    --host) HOST="${2:-}"; shift 2 ;;
    --user) LOGIN_USER="${2:-}"; shift 2 ;;
    --key) KEYFILE="${2:-}"; shift 2 ;;
    --port) PORT="${2:-}"; shift 2 ;;
    --import) SRC="${2:-}"; shift 2 ;;
    --write-ssh-config) WRITE_SSH=1; shift ;;
    --test) DO_TEST=1; shift ;;
    --force) FORCE=1; shift ;;
    --list) LIST=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "未知参数: $1" >&2; usage; exit 2 ;;
  esac
done

if [ "$LIST" -eq 1 ]; then
  [ -f "$KEYS_DIR/hosts.conf" ] || die "尚未登记主机：$KEYS_DIR/hosts.conf 不存在"
  printf '%-16s %-32s %-6s %-12s %s\n' ALIAS HOST PORT USER KEY_FILE
  awk -F'|' 'NR>1 && NF>=5 {printf "%-16s %-32s %-6s %-12s %s\n",$1,$2,$3,$4,$5}' "$KEYS_DIR/hosts.conf"
  exit 0
fi

[ -n "$ALIAS" ] && [ -n "$HOST" ] && [ -n "$LOGIN_USER" ] && [ -n "$KEYFILE" ] || { usage; exit 2; }

case "$ALIAS" in *[!A-Za-z0-9._-]*) die "别名只允许字母、数字、点、下划线、短横线: $ALIAS" ;; esac
case "$HOST" in *[!A-Za-z0-9.:_-]*) die "主机名包含非法字符: $HOST" ;; esac
case "$LOGIN_USER" in *[!A-Za-z0-9._-]*) die "用户名包含非法字符: $LOGIN_USER" ;; esac
case "$KEYFILE" in */*|*..*) die "密钥文件名必须是 keys/ 下的纯文件名: $KEYFILE" ;; esac
case "$PORT" in ''|*[!0-9]*) die "端口必须是数字: $PORT" ;; esac

umask 077
mkdir -p "$KEYS_DIR"
chmod 700 "$KEYS_DIR" 2>/dev/null || true

if [ ! -f "$KEYS_DIR/README.md" ] && [ -f "$SKILL_DIR/assets/keys-template/README.md" ]; then
  cp "$SKILL_DIR/assets/keys-template/README.md" "$KEYS_DIR/README.md"
fi

HC="$KEYS_DIR/hosts.conf"
if [ ! -f "$HC" ]; then
  printf '# alias|host|port|user|key_file|note\n' > "$HC"
  chmod 600 "$HC" 2>/dev/null || true
fi

if [ -n "$SRC" ]; then
  [ -f "$SRC" ] || die "导入源不存在: $SRC"
  DEST="$KEYS_DIR/$KEYFILE"
  if [ -e "$DEST" ] && [ "$FORCE" -eq 0 ]; then
    die "$DEST 已存在；确认覆盖请加 --force"
  fi
  cp -f "$SRC" "$DEST"
  chmod 600 "$DEST" 2>/dev/null || true
fi

KP="$KEYS_DIR/$KEYFILE"
[ -f "$KP" ] || die "密钥不存在: $KP（用 --import 导入，或把私钥放进 keys/）"
chmod 600 "$KP" 2>/dev/null || true

grep -q 'PRIVATE KEY' "$KP" || die "$KP 不像 OpenSSH/PEM 私钥（不支持 PPK 等格式，请先转换）"

PUB="$KP.pub"
if [ ! -s "$PUB" ]; then
  if ssh-keygen -y -P '' -f "$KP" > "$PUB" 2>/dev/null; then
    chmod 644 "$PUB" 2>/dev/null || true
  else
    rm -f "$PUB"
    warn "无法导出公钥：密钥可能带口令，或格式不受支持；Agent 非交互场景建议使用无口令专用密钥"
  fi
fi

FP=""
if [ -s "$PUB" ]; then
  FP=$(ssh-keygen -lf "$PUB" 2>/dev/null | awk '{print $2}' || true)
fi

LINE="$ALIAS|$HOST|$PORT|$LOGIN_USER|$KEYFILE"
OLD=$(awk -F'|' -v a="$ALIAS" '$1==a {print; exit}' "$HC" || true)
if [ -n "$OLD" ]; then
  OLD5=$(printf '%s' "$OLD" | cut -d'|' -f1-5)
  if [ "$OLD5" = "$LINE" ]; then
    ok "hosts.conf 已有相同登记: $ALIAS"
  elif [ "$FORCE" -eq 1 ]; then
    TMP=$(mktemp)
    awk -F'|' -v a="$ALIAS" -v line="$LINE" '$1==a {print line; next} {print}' "$HC" > "$TMP"
    cat "$TMP" > "$HC"
    rm -f "$TMP"
    chmod 600 "$HC" 2>/dev/null || true
    ok "hosts.conf 已更新: $ALIAS"
  else
    die "别名 $ALIAS 已登记且参数不同；确认替换请加 --force（现有: $OLD5）"
  fi
else
  printf '%s\n' "$LINE" >> "$HC"
  ok "hosts.conf 已登记: $ALIAS"
fi

if [ "$WRITE_SSH" -eq 1 ]; then
  SSHDIR="$HOME/.ssh"
  CFG="$SSHDIR/config"
  mkdir -p "$SSHDIR"
  chmod 700 "$SSHDIR" 2>/dev/null || true
  if [ -f "$CFG" ]; then
    BAK="$CFG.bak.$(date +%Y%m%d%H%M%S)"
    cp "$CFG" "$BAK"
    ok "已备份: $BAK"
  fi
  if awk -v a="$ALIAS" 'tolower($1)=="host" {for(i=2;i<=NF;i++) if($i==a) f=1} END{exit !f}' "$CFG" 2>/dev/null; then
    warn "~/.ssh/config 已存在 Host $ALIAS，未自动改写；确认后可手动调整"
  else
    CFG_KEY="$KP"
    if command -v cygpath >/dev/null 2>&1; then
      CFG_KEY=$(cygpath -m "$KP")
    fi
    {
      printf '\n# >>> server-deploy:%s >>>\n' "$ALIAS"
      printf 'Host %s\n' "$ALIAS"
      printf '  HostName %s\n' "$HOST"
      printf '  User %s\n' "$LOGIN_USER"
      printf '  Port %s\n' "$PORT"
      printf '  IdentityFile "%s"\n' "$CFG_KEY"
      printf '  IdentitiesOnly yes\n'
      printf '  BatchMode yes\n'
      printf '  ConnectTimeout 10\n'
      printf '# <<< server-deploy:%s <<<\n' "$ALIAS"
    } >> "$CFG"
    chmod 600 "$CFG" 2>/dev/null || true
    ok "已写入 ~/.ssh/config 别名: $ALIAS"
  fi
fi

printf '\n-- 登记结果 --\n'
printf '别名:   %s\n' "$ALIAS"
printf '主机:   %s@%s:%s\n' "$LOGIN_USER" "$HOST" "$PORT"
printf '密钥:   keys/%s\n' "$KEYFILE"
if [ -n "$FP" ]; then
  printf '指纹:   %s（首次连接请与服务器控制台核对）\n' "$FP"
fi
printf '用法:   ssh %s\n' "$ALIAS"

if [ "$DO_TEST" -eq 1 ]; then
  if ssh -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new \
       -o IdentitiesOnly=yes -i "$KP" -p "$PORT" "$LOGIN_USER@$HOST" \
       'echo CONNECT_OK; hostname' 2>&1 | sed 's/^/  /'; then
    ok "连接测试通过"
  else
    warn "连接测试失败：检查安全组/主机防火墙、密钥是否已写入服务器 authorized_keys、密钥是否带口令"
    exit 3
  fi
fi
