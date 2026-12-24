#!/usr/bin/env bash
# 部署执行器：默认只演练；加 --apply 才真正变更。
# 不做 prune / down -v / 删除操作。
set -euo pipefail

DIR=""
APPLY=0
HEALTH_URL=""
TIMEOUT=180
RECORD_DIR="${HOME}/.deploy-records"

have() { command -v "$1" >/dev/null 2>&1; }
usage() {
  cat <<'EOF'
用法: deploy.sh --dir <compose目录> [--apply] [--health-url URL] [--timeout 180] [--record-dir DIR]

默认演练（不修改任何状态）。--apply 才执行拉取、启动和健康等待。
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --dir) DIR="${2:-}"; shift 2 ;;
    --apply) APPLY=1; shift ;;
    --health-url) HEALTH_URL="${2:-}"; shift 2 ;;
    --timeout) TIMEOUT="${2:-180}"; shift 2 ;;
    --record-dir) RECORD_DIR="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "未知参数: $1"; usage; exit 2 ;;
  esac
done

[ -n "$DIR" ] || { usage; exit 2; }
[ -d "$DIR" ] || { echo "目录不存在: $DIR"; exit 2; }
cd "$DIR"

COMPOSE=()
if docker compose version >/dev/null 2>&1; then
  COMPOSE=(docker compose)
elif have docker-compose; then
  COMPOSE=(docker-compose)
else
  echo "未找到 docker compose"; exit 1
fi

CF=""
for f in compose.yaml compose.yml docker-compose.yml docker-compose.yaml; do
  if [ -f "$f" ]; then CF="$f"; break; fi
done
[ -n "$CF" ] || { echo "目录中没有 compose 文件: $DIR"; exit 2; }

if ! "${COMPOSE[@]}" -f "$CF" config -q; then
  echo "compose 配置无效，终止"; exit 2
fi

IMAGES=$("${COMPOSE[@]}" -f "$CF" config --images 2>/dev/null \
  || grep -E '^[[:space:]]*image:' "$CF" | sed -E "s/^[[:space:]]*image:[[:space:]]*//; s/[\"']//g" \
  || true)

if [ "$APPLY" -eq 0 ]; then
  echo "== 演练模式（未做任何变更）=="
  echo "目录: $DIR"
  echo "compose: $CF"
  echo
  echo "-- 服务 --"
  "${COMPOSE[@]}" -f "$CF" config --services 2>/dev/null || true
  echo
  echo "-- 镜像 --"
  printf '%s\n' "$IMAGES" | sed '/^$/d'
  echo
  echo "-- 将执行 --"
  echo "1) ${COMPOSE[*]} -f $CF pull"
  echo "2) ${COMPOSE[*]} -f $CF up -d --remove-orphans"
  echo "3) 等待容器 running/healthy，最多 ${TIMEOUT}s"
  [ -n "$HEALTH_URL" ] && echo "4) 检查 $HEALTH_URL"
  echo
  echo "确认后加 --apply 执行。"
  exit 0
fi

TS=$(date +%F-%H%M%S)
PROJECT=$(basename "$DIR" | tr -c 'A-Za-z0-9._-' '_')
mkdir -p "$RECORD_DIR"
chmod 700 "$RECORD_DIR" 2>/dev/null || true
REC="$RECORD_DIR/$PROJECT-$TS.log"

{
  echo "time=$TS"
  echo "dir=$DIR"
  echo "compose=$CF"
  echo "compose_sha256=$(sha256sum "$CF" | awk '{print $1}')"
  echo "images:"
  printf '%s\n' "$IMAGES" | sed '/^$/d'
  echo "containers_before:"
  "${COMPOSE[@]}" -f "$CF" ps 2>&1 || true
} >> "$REC"

echo "== 拉取镜像 =="
if ! "${COMPOSE[@]}" -f "$CF" pull 2>&1 | tee -a "$REC"; then
  echo "[WARN] 部分镜像拉取失败，继续尝试启动；若启动失败再排查网络与镜像源"
fi

echo "== 启动容器 =="
if ! "${COMPOSE[@]}" -f "$CF" up -d --remove-orphans 2>&1 | tee -a "$REC"; then
  echo "启动失败，最近日志："
  "${COMPOSE[@]}" -f "$CF" logs --tail=100 2>&1 | tee -a "$REC" || true
  echo "记录：$REC"
  exit 4
fi

echo "== 等待就绪（最多 ${TIMEOUT}s）=="
END=$((SECONDS + TIMEOUT))
while :; do
  IDS=$("${COMPOSE[@]}" -f "$CF" ps -q 2>/dev/null || true)
  if [ -z "$IDS" ]; then
    if [ "$SECONDS" -ge "$END" ]; then
      echo "[ERROR] 没有运行中的容器"
      exit 5
    fi
    sleep 2
    continue
  fi

  ALL_OK=1
  for id in $IDS; do
    STATE=$(docker inspect -f '{{.State.Status}}' "$id" 2>/dev/null || echo unknown)
    HEALTH=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$id" 2>/dev/null || echo none)
    case "$STATE" in
      running) ;;
      *) ALL_OK=0 ;;
    esac
    case "$HEALTH" in
      healthy|none) ;;
      *) ALL_OK=0 ;;
    esac
  done

  if [ "$ALL_OK" -eq 1 ]; then
    echo "[OK] 所有容器 running 且健康状态正常"
    break
  fi

  if [ "$SECONDS" -ge "$END" ]; then
    echo "[ERROR] 等待超时，当前状态："
    "${COMPOSE[@]}" -f "$CF" ps 2>&1 | tee -a "$REC" || true
    for id in $IDS; do
      docker inspect -f '{{.Name}} status={{.State.Status}} health={{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}} exit={{.State.ExitCode}} restarts={{.RestartCount}}' "$id" 2>/dev/null || true
    done | tee -a "$REC"
    "${COMPOSE[@]}" -f "$CF" logs --tail=120 2>&1 | tee -a "$REC" || true
    echo "回滚：恢复上一版镜像 tag 后执行 ${COMPOSE[*]} -f $CF up -d"
    echo "记录：$REC"
    exit 6
  fi

  sleep 3
done

if [ -n "$HEALTH_URL" ]; then
  echo "== 健康检查 $HEALTH_URL =="
  if ! have curl; then
    echo "[WARN] 无 curl，跳过 HTTP 检查"
  else
    CODE=""
    for _ in $(seq 1 20); do
      CODE=$(curl -s -o /dev/null -m 5 -w '%{http_code}' "$HEALTH_URL" 2>/dev/null || true)
      case "$CODE" in
        2*|3*|401|403) break ;;
      esac
      sleep 2
    done
    echo "HTTP 状态码: ${CODE:-000}" | tee -a "$REC"
    case "$CODE" in
      2*|3*|401|403) ;;
      *)
        echo "[ERROR] 健康检查未通过（${CODE:-000}），请查看日志"
        "${COMPOSE[@]}" -f "$CF" logs --tail=100 2>&1 | tee -a "$REC" || true
        echo "记录：$REC"
        exit 7
        ;;
    esac
  fi
fi

{
  echo "result=success"
  echo "time_end=$(date '+%F %T')"
  echo "containers_after:"
  "${COMPOSE[@]}" -f "$CF" ps 2>&1 || true
  echo "rollback_hint=恢复上一版 image tag 后执行 ${COMPOSE[*]} -f $CF up -d"
} >> "$REC"

echo "== 完成 =="
echo "部署记录: $REC"
echo "下一步: 检查日志、端口监听、外网访问与云安全组"
