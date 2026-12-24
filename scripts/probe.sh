#!/usr/bin/env bash
# 只读环境探测：不修改任何系统状态，输出可直接回传分析。
set -uo pipefail
export LC_ALL=C

section() { printf '\n===== %s =====\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*"; }
have() { command -v "$1" >/dev/null 2>&1; }

section "基础信息"
printf 'time: %s\n' "$(date '+%F %T %Z')"
printf 'host: %s\n' "$(hostname 2>/dev/null || echo unknown)"
printf 'user: %s (uid=%s)\n' "$(id -un 2>/dev/null || echo unknown)" "$(id -u 2>/dev/null || echo '?')"
printf 'uptime: %s\n' "$(uptime -p 2>/dev/null || uptime 2>/dev/null || echo unknown)"
printf 'virt: %s\n' "$(systemd-detect-virt 2>/dev/null || echo unknown)"

section "操作系统"
if [ -r /etc/os-release ]; then
  # shellcheck disable=SC1091
  . /etc/os-release
  printf 'os: %s\n' "${PRETTY_NAME:-unknown}"
  printf 'id: %s version: %s\n' "${ID:-?}" "${VERSION_ID:-?}"
else
  warn '/etc/os-release 不可读'
fi
printf 'kernel: %s\n' "$(uname -r 2>/dev/null || echo unknown)"
printf 'arch: %s\n' "$(uname -m 2>/dev/null || echo unknown)"

section "资源"
printf 'cpu_cores: %s\n' "$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo unknown)"
free -m 2>/dev/null || warn 'free 不可用'
printf '\n-- disk --\n'
df -hT / /var /opt /var/lib/docker 2>/dev/null | awk 'NR==1 || !seen[$0]++'
printf '\n-- inode --\n'
df -i / /var 2>/dev/null | awk 'NR==1 || !seen[$0]++'
printf '\n-- swap --\n'
swapon --show 2>/dev/null || echo 'no swap'

section "包管理器"
for pm in dnf yum apt-get rpm; do
  if have "$pm"; then
    printf '%s: %s\n' "$pm" "$("$pm" --version 2>/dev/null | head -1)"
  fi
done

section "Docker"
if have docker; then
  docker --version 2>&1 | head -1
  if docker compose version >/dev/null 2>&1; then
    docker compose version 2>/dev/null | head -1
  else
    echo 'compose_v2: unavailable'
    have docker-compose && docker-compose --version 2>/dev/null | head -1
  fi
  docker info --format 'daemon: version={{.ServerVersion}} storage={{.Driver}} cgroup={{.CgroupVersion}} root={{.DockerRootDir}}' 2>&1 | head -1
  docker info --format 'live_restore={{.LiveRestoreEnabled}}' 2>&1 | head -1
  printf 'registry_mirrors: '
  docker info --format '{{json .RegistryConfig.Mirrors}}' 2>&1 | head -1
  printf '\n-- compose projects --\n'
  docker compose ls 2>/dev/null | head -20 || true
  printf '\n-- containers --\n'
  docker ps -a --format 'table {{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}' 2>&1 | head -40
  printf '\n-- images --\n'
  docker images --format '{{.Repository}}:{{.Tag}} {{.ID}}' 2>&1 | head -30
  printf '\n-- system df --\n'
  docker system df 2>&1 | head -20
  printf '\n-- networks --\n'
  docker network ls 2>&1 | head -20
  printf '\n-- volumes (first 30) --\n'
  docker volume ls 2>&1 | head -30
else
  echo 'docker: not installed'
fi

section "服务状态"
if have systemctl; then
  for svc in docker firewalld ufw chronyd sshd; do
    if systemctl list-unit-files --no-legend "${svc}.service" 2>/dev/null | grep -q .; then
      printf '%-10s active=%-10s enabled=%s\n' \
        "$svc" \
        "$(systemctl is-active "$svc" 2>/dev/null || true)" \
        "$(systemctl is-enabled "$svc" 2>/dev/null || true)"
    fi
  done
  printf '\n-- failed units --\n'
  systemctl --failed --no-legend 2>/dev/null | head -20 || true
else
  echo 'systemctl: unavailable'
fi

section "控制面板"
PANEL=0
if pgrep -f 'BT-Panel' >/dev/null 2>&1; then echo 'panel: BT-Panel (宝塔)'; PANEL=1; fi
if pgrep -f '1panel' >/dev/null 2>&1; then echo 'panel: 1Panel'; PANEL=1; fi
for d in /www/server/panel /opt/1panel; do
  [ -d "$d" ] && echo "panel_dir: $d"
done
if [ "$PANEL" -eq 1 ]; then
  printf '\n-- panel listeners --\n'
  ss -ltnp 2>/dev/null | grep -Ei 'BT-Panel|1panel' || true
  printf '\n-- panel dirs --\n'
  [ -d /www/server/panel/vhost/nginx ] && echo '/www/server/panel/vhost/nginx'
  [ -d /opt/1panel/apps ] && echo '/opt/1panel/apps'
else
  echo 'panel: not detected'
fi

section "防火墙"
if systemctl is-active --quiet firewalld 2>/dev/null; then
  firewall-cmd --state 2>&1 || true
  firewall-cmd --list-all 2>&1 | head -40 || true
else
  echo 'firewalld: not active'
fi
if have ufw; then ufw status 2>&1 | head -20 || true; fi
printf '\n-- iptables INPUT (first 20) --\n'
iptables -S INPUT 2>/dev/null | head -20 || true
printf '\n-- iptables DOCKER-USER --\n'
iptables -S DOCKER-USER 2>/dev/null | head -10 || true
if iptables -S INPUT 2>/dev/null | grep -q 'IN_BT'; then
  echo 'firewall_manager: 宝塔 IN_BT 链（firewalld 规则可能不生效）'
fi

section "SELinux"
if have getenforce; then getenforce 2>&1; else echo 'getenforce: unavailable'; fi

section "监听端口"
if have ss; then
  ss -tulpn 2>/dev/null | head -80
elif have netstat; then
  netstat -tulpn 2>/dev/null | head -80
else
  warn 'ss/netstat 均不可用'
fi

section "公网监听"
ss -ltn 2>/dev/null | awk 'NR>1 && ($4 ~ /^(0\.0\.0\.0|\*|\[::\]):/) {print $4}' | sort -u

section "时间与 DNS"
if have timedatectl; then timedatectl 2>/dev/null | head -12; fi
if have chronyc; then chronyc tracking 2>/dev/null | head -6 || true; fi
printf '\n-- resolv.conf --\n'
grep -v '^#' /etc/resolv.conf 2>/dev/null | head -10 || true
if getent hosts mirrors.aliyun.com >/dev/null 2>&1; then
  echo 'dns: ok'
else
  warn 'dns: mirrors.aliyun.com 解析失败'
fi

section "目录与权限"
ls -ld /opt /var/lib/docker 2>/dev/null || true
printf '\n-- /opt entries --\n'
ls -la /opt 2>/dev/null | head -20 || true
printf '\n-- sudo --\n'
if sudo -n true 2>/dev/null; then echo 'sudo: passwordless'; else echo 'sudo: password required or unavailable'; fi

section "告警汇总"
ss -ltn 2>/dev/null \
  | awk 'NR>1 && ($4 ~ /^(0\.0\.0\.0|\*|\[::\]):/) {print $4}' \
  | sort -u \
  | grep -Ev ':(22|80|443)$' \
  | while IFS= read -r addr; do
      port="${addr##*:}"
      case "$port" in
        3306|5432|6379|27017|1433|9200|11211|8888|33219|888|8443|21|23|111|2375|2376)
          printf '[WARN][高危] 端口对公网监听: %s\n' "$addr" ;;
        *)
          printf '[WARN] 端口对公网监听: %s\n' "$addr" ;;
      esac
    done
df -P /var 2>/dev/null | awk 'NR==2 {gsub("%","",$5); if ($5+0 >= 80) print "[WARN] /var 使用率 " $5 "%"}'
free -m 2>/dev/null | awk 'NR==2 {if ($7+0 < 1024) print "[WARN] 可用内存不足 1GB: " $7 "MB（避免部署重型应用）"}'
free -m 2>/dev/null | awk 'NR==3 {if ($3+0 >= 256) print "[WARN] swap 已使用 " $3 "MB，存在内存压力"}'
echo '探测完成（只读）'
