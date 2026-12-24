#!/usr/bin/env bash
# 部署前检查：只读。ERROR 必须解决，WARN 需向用户说明。
set -euo pipefail

DIR=""
PORTS=""
MIN_DISK_GB=5
MIN_MEM_MB=512
ERRORS=0
WARNINGS=0

err()  { printf '[ERROR] %s\n' "$*"; ERRORS=$((ERRORS + 1)); }
warn() { printf '[WARN]  %s\n' "$*"; WARNINGS=$((WARNINGS + 1)); }
ok()   { printf '[OK]    %s\n' "$*"; }
have() { command -v "$1" >/dev/null 2>&1; }

usage() {
  cat <<'EOF'
用法: preflight.sh --dir <compose目录> [--ports 80,443] [--min-disk-gb 5] [--min-mem-mb 512]
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --dir) DIR="${2:-}"; shift 2 ;;
    --ports) PORTS="${2:-}"; shift 2 ;;
    --min-disk-gb) MIN_DISK_GB="${2:-5}"; shift 2 ;;
    --min-mem-mb) MIN_MEM_MB="${2:-512}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "未知参数: $1"; usage; exit 2 ;;
  esac
done

[ -n "$DIR" ] || { usage; exit 2; }
[ -d "$DIR" ] || { echo "目录不存在: $DIR"; exit 2; }
cd "$DIR"

COMPOSE=()
if docker info >/dev/null 2>&1; then
  ok "docker daemon 可访问"
  LR=$(docker info --format '{{.LiveRestoreEnabled}}' 2>/dev/null || true)
  RUNNING=$(docker ps -q 2>/dev/null | wc -l | tr -d ' ')
  if [ "$LR" != "true" ] && [ "${RUNNING:-0}" -gt 0 ]; then
    warn "Docker live-restore 未开启，重启 Docker 会停止 ${RUNNING} 个运行中容器"
  fi
else
  err "docker daemon 不可用（未启动或无权限）"
fi

if docker compose version >/dev/null 2>&1; then
  COMPOSE=(docker compose)
  ok "使用 docker compose (v2)"
elif have docker-compose; then
  COMPOSE=(docker-compose)
  warn "使用旧版 docker-compose，建议安装 docker-compose-plugin"
else
  echo "未找到 docker compose"; exit 1
fi

CF=""
for f in compose.yaml compose.yml docker-compose.yml docker-compose.yaml; do
  if [ -f "$f" ]; then CF="$f"; break; fi
done
if [ -z "$CF" ]; then
  echo "目录中没有 compose 文件: $DIR"; exit 2
fi
ok "compose 文件: $CF"

for p in 80 443; do
  if have ss && ss -ltnH "sport = :$p" 2>/dev/null | grep -q .; then
    warn "端口 $p 已被占用，确认是否为面板/现有 Web 服务；不要用容器 nginx 抢占"
  fi
done
if pgrep -f 'BT-Panel' >/dev/null 2>&1; then
  warn "检测到宝塔面板：80/443/888 可能由面板管理，新站点建议在面板建反代"
fi
if pgrep -f '1panel' >/dev/null 2>&1; then
  warn "检测到 1Panel：优先通过面板管理站点与证书"
fi
if iptables -S INPUT 2>/dev/null | grep -q 'IN_BT'; then
  warn "防火墙由宝塔 IN_BT 链接管，firewalld 规则可能不生效"
fi

if "${COMPOSE[@]}" -f "$CF" config -q 2>/tmp/preflight-compose.err; then
  ok "compose 配置语法有效"
else
  err "compose 配置无效:"
  sed 's/^/        /' /tmp/preflight-compose.err || true
fi

if [ -f .env ]; then
  if [ -n "$(find .env -maxdepth 0 -perm /077 -print -quit 2>/dev/null)" ]; then
    warn ".env 权限过宽（$(stat -c '%a' .env 2>/dev/null)），建议 chmod 600"
  else
    ok ".env 权限正常"
  fi
elif grep -q 'env_file' "$CF" 2>/dev/null; then
  warn "compose 引用了 env_file，但 .env 不存在"
fi

TARGET=/var/lib/docker
[ -d "$TARGET" ] || TARGET=/var
[ -d "$TARGET" ] || TARGET=/
AVAIL_GB=$(df -Pk "$TARGET" 2>/dev/null | awk 'NR==2 {printf "%d", $4/1024/1024}')
AVAIL_GB=${AVAIL_GB:-0}
if [ "$AVAIL_GB" -lt "$MIN_DISK_GB" ]; then
  err "磁盘可用 ${AVAIL_GB}GB，低于 ${MIN_DISK_GB}GB"
else
  ok "磁盘可用 ${AVAIL_GB}GB（$TARGET）"
fi

MEM_MB=$(awk '/MemAvailable/ {print int($2/1024)}' /proc/meminfo 2>/dev/null || echo 0)
MEM_MB=${MEM_MB:-0}
if [ "$MEM_MB" -lt "$MIN_MEM_MB" ]; then
  err "可用内存 ${MEM_MB}MB，低于 ${MIN_MEM_MB}MB"
else
  ok "可用内存 ${MEM_MB}MB"
fi
if [ "$MEM_MB" -lt 1024 ]; then
  warn "可用内存仅 ${MEM_MB}MB，只适合轻量服务；GitLab/Nextcloud 等重型应用不要部署"
fi
SWAP_USED=$(free -m 2>/dev/null | awk 'NR==3 {print $3}' || true)
if [ "${SWAP_USED:-0}" -gt 256 ]; then
  warn "swap 已使用 ${SWAP_USED}MB，存在内存压力"
fi

if have timedatectl; then
  SYNC=$(timedatectl show -p NTPSynchronized --value 2>/dev/null || echo unknown)
  if [ "$SYNC" = "yes" ]; then
    ok "NTP 已同步"
  else
    warn "NTP 未同步（$SYNC），可能影响 TLS/数据库/日志"
  fi
fi

while IFS= read -r img; do
  [ -n "$img" ] || continue
  last="${img##*/}"
  if [[ "$img" == *:latest ]]; then
    warn "使用 :latest 镜像: $img"
  elif [[ "$last" != *:* ]]; then
    warn "镜像未固定 tag: $img"
  fi
done < <(grep -E '^[[:space:]]*image:' "$CF" 2>/dev/null | sed -E "s/^[[:space:]]*image:[[:space:]]*//; s/[\"']//g" | sort -u)

if grep -Eq 'privileged:[[:space:]]*true' "$CF"; then
  err "检测到 privileged: true（高危，需明确确认）"
fi
if grep -q '/var/run/docker.sock' "$CF"; then
  warn "挂载了 docker.sock，容器等价于 root"
fi
if grep -Eq 'network_mode:[[:space:]]*["'"'"']?host' "$CF"; then
  warn "使用 host 网络，端口与宿主机共享"
fi
if ! grep -Eq 'restart:' "$CF"; then
  warn "未设置 restart 策略，宿主机重启后服务不会自动恢复"
fi
if ! grep -Eq 'healthcheck:' "$CF"; then
  warn "未配置 healthcheck，无法判断服务是否真正就绪"
fi

while IFS= read -r line; do
  [ -n "$line" ] || continue
  case "$line" in
    *127.0.0.1:*) ;;
    *) warn "端口可能对公网开放: $(printf '%s' "$line" | sed 's/^[[:space:]]*//')" ;;
  esac
done < <(grep -E '^[[:space:]]*-[[:space:]]*["'"'"']?[0-9.]+:[0-9]+' "$CF" 2>/dev/null)

if [ -n "$PORTS" ] && have ss; then
  IFS=',' read -ra PLIST <<< "$PORTS"
  for p in "${PLIST[@]}"; do
    p="${p// /}"
    [ -n "$p" ] || continue
    if ss -ltnH "sport = :$p" 2>/dev/null | grep -q .; then
      warn "端口 $p 已在监听（可能是本服务已运行）"
    else
      ok "端口 $p 空闲"
    fi
  done
fi

if systemctl is-active --quiet firewalld 2>/dev/null; then
  OPEN=$(firewall-cmd --list-ports 2>/dev/null || true)
  ok "firewalld 运行中，已开放端口: ${OPEN:-无}"
  warn "Docker 发布端口会绕过 firewalld，公网边界以云安全组为准"
fi

CG=$(docker info --format '{{.CgroupVersion}}' 2>/dev/null || true)
if [ "$CG" = "2" ]; then
  ok "cgroup v2（阿里云 Linux 3 默认，老应用需验证兼容性）"
fi

printf '\n检查完成: errors=%d warnings=%d\n' "$ERRORS" "$WARNINGS"
[ "$ERRORS" -eq 0 ] || exit 1
