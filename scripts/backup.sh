#!/usr/bin/env bash
# 备份：配置 + 数据库 dump + 命名卷（可选绑定目录）。只读取业务数据，不修改容器配置。
set -euo pipefail

DIR=""
DEST=""
INCLUDE_BINDS=0
KEEP=0
DBS=()
FAILED=0

have() { command -v "$1" >/dev/null 2>&1; }
warn() { printf '[WARN]  %s\n' "$*" >&2; }
usage() {
  cat <<'EOF'
用法: backup.sh --dir <compose目录> --dest <备份目录> [--db mysql:服务名] [--db postgres:服务名] [--db redis:服务名] [--include-binds] [--keep N]

示例: backup.sh --dir /opt/app --dest /opt/backup --db mysql:db --keep 7
说明: 备份文件以 <目录名>- 开头；--keep 按文件修改时间保留最近 N 份。
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --dir) DIR="${2:-}"; shift 2 ;;
    --dest) DEST="${2:-}"; shift 2 ;;
    --db) DBS+=("${2:-}"); shift 2 ;;
    --include-binds) INCLUDE_BINDS=1; shift ;;
    --keep) KEEP="${2:-0}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "未知参数: $1"; usage; exit 2 ;;
  esac
done

[ -n "$DIR" ] && [ -n "$DEST" ] || { usage; exit 2; }
[ -d "$DIR" ] || { echo "目录不存在: $DIR"; exit 2; }
case "$DEST" in *" "*) echo "备份目录路径不要包含空格"; exit 2 ;; esac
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

TS=$(date +%F-%H%M%S)
PROJECT=$(basename "$DIR" | tr -c 'A-Za-z0-9._-' '_')
mkdir -p "$DEST"
chmod 700 "$DEST" 2>/dev/null || true

echo "== 备份项目 $PROJECT -> $DEST =="

echo "-- 配置 --"
FILES=()
for f in "$CF" .env; do [ -f "$f" ] && FILES+=("$f"); done
[ -d conf ] && FILES+=(conf)
if [ "${#FILES[@]}" -gt 0 ]; then
  tar czf "$DEST/$PROJECT-config-$TS.tar.gz" -C "$DIR" "${FILES[@]}"
  chmod 600 "$DEST/$PROJECT-config-$TS.tar.gz"
  echo "  $(basename "$DEST/$PROJECT-config-$TS.tar.gz")"
else
  warn "没有可备份的配置文件"
fi

echo "-- 数据库 dump --"
for spec in "${DBS[@]:-}"; do
  [ -n "$spec" ] || continue
  TYPE="${spec%%:*}"
  SVC="${spec#*:}"
  if [ "$TYPE" = "$spec" ] || [ -z "$SVC" ]; then
    warn "忽略无效的 --db 参数: $spec（格式 type:service）"
    continue
  fi
  TMP=$(mktemp "$DEST/.dump.XXXXXX")
  case "$TYPE" in
    mysql)
      if "${COMPOSE[@]}" -f "$CF" exec -T "$SVC" sh -c \
        'exec mysqldump --all-databases --single-transaction --quick --no-tablespaces -uroot -p"$MYSQL_ROOT_PASSWORD"' > "$TMP"; then
        mv "$TMP" "$DEST/$PROJECT-mysql-$SVC-$TS.sql"
        chmod 600 "$DEST/$PROJECT-mysql-$SVC-$TS.sql"
        echo "  $PROJECT-mysql-$SVC-$TS.sql"
      else
        rm -f "$TMP"; warn "MySQL dump 失败: $SVC"; FAILED=1
      fi
      ;;
    postgres)
      if "${COMPOSE[@]}" -f "$CF" exec -T "$SVC" sh -c \
        'exec pg_dumpall -U "$POSTGRES_USER"' > "$TMP"; then
        mv "$TMP" "$DEST/$PROJECT-pg-$SVC-$TS.sql"
        chmod 600 "$DEST/$PROJECT-pg-$SVC-$TS.sql"
        echo "  $PROJECT-pg-$SVC-$TS.sql"
      else
        rm -f "$TMP"; warn "PostgreSQL dump 失败: $SVC"; FAILED=1
      fi
      ;;
    redis)
      rm -f "$TMP"
      if "${COMPOSE[@]}" -f "$CF" exec -T "$SVC" sh -c \
        'redis-cli -a "$REDIS_PASSWORD" --no-auth-warning SAVE' >/dev/null; then
        echo "  Redis SAVE 已执行（数据随后随卷备份）"
      else
        warn "Redis SAVE 失败: $SVC"; FAILED=1
      fi
      ;;
    *)
      rm -f "$TMP"
      warn "不支持的数据库类型: $TYPE"
      ;;
  esac
done

echo "-- 数据卷 --"
IDS=$("${COMPOSE[@]}" -f "$CF" ps -aq 2>/dev/null || true)
PROJECT_ID="${COMPOSE_PROJECT_NAME:-}"
if [ -z "$PROJECT_ID" ]; then
  PROJECT_ID=$(awk '/^name:[[:space:]]*/{sub(/^name:[[:space:]]*/, ""); gsub(/["'\'']/, ""); print; exit}' "$CF" 2>/dev/null || true)
fi
[ -n "$PROJECT_ID" ] || PROJECT_ID=$(basename "$DIR")
VOLUMES=$(
  {
    for id in $IDS; do
      docker inspect -f '{{range .Mounts}}{{if eq .Type "volume"}}{{.Name}}{{"\n"}}{{end}}{{end}}' "$id" 2>/dev/null || true
    done
    docker volume ls -q --filter "label=com.docker.compose.project=$PROJECT_ID" 2>/dev/null || true
  } | sort -u
)
if [ -z "$VOLUMES" ]; then
  echo "  无命名卷"
else
  while IFS= read -r vol; do
    [ -n "$vol" ] || continue
    if docker run --rm \
      -v "$vol:/src:ro" \
      -v "$DEST:/backup" \
      alpine:3.20 tar czf "/backup/$PROJECT-vol-$vol-$TS.tar.gz" -C /src .; then
      chmod 600 "$DEST/$PROJECT-vol-$vol-$TS.tar.gz"
      echo "  $PROJECT-vol-$vol-$TS.tar.gz"
    else
      warn "卷备份失败: $vol"; FAILED=1
    fi
  done <<< "$VOLUMES"
fi

echo "-- 绑定目录 --"
if [ "$INCLUDE_BINDS" -eq 1 ] && [ -n "$IDS" ]; then
  BINDS=$(
    for id in $IDS; do
      docker inspect -f '{{range .Mounts}}{{if eq .Type "bind"}}{{.Source}}{{"\n"}}{{end}}{{end}}' "$id" 2>/dev/null || true
    done | sort -u
  )
  while IFS= read -r src; do
    [ -n "$src" ] || continue
    case "$src" in
      /proc*|/sys*|/dev*|/var/run/docker.sock|/etc/localtime|/etc/timezone)
        warn "跳过系统路径: $src"; continue ;;
    esac
    [ -e "$src" ] || { warn "绑定路径不存在: $src"; continue; }
    SAFE=$(printf '%s' "$src" | sed 's#^/##; s#[^A-Za-z0-9._-]#_#g')
    if tar czf "$DEST/$PROJECT-bind-$SAFE-$TS.tar.gz" -C / "$src" 2>/dev/null; then
      chmod 600 "$DEST/$PROJECT-bind-$SAFE-$TS.tar.gz"
      echo "  $PROJECT-bind-$SAFE-$TS.tar.gz"
    else
      warn "绑定目录备份失败: $src"; FAILED=1
    fi
  done <<< "$BINDS"
else
  echo "  跳过（需要 --include-binds）"
fi

echo "-- 校验和 --"
(
  cd "$DEST"
  find . -maxdepth 1 -type f -name "${PROJECT}-*" ! -name "${PROJECT}-SHA256SUMS" \
    -exec sha256sum {} + | sed 's#\./##' > "${PROJECT}-SHA256SUMS"
)
chmod 600 "$DEST/$PROJECT-SHA256SUMS"
echo "  $PROJECT-SHA256SUMS"

if [ "$KEEP" -gt 0 ]; then
  echo "-- 保留最近 $KEEP 份 --"
  mapfile -t OLD < <(
    find "$DEST" -maxdepth 1 -type f -name "${PROJECT}-*" ! -name "${PROJECT}-SHA256SUMS" \
      -printf '%T@ %p\n' | sort -rn | cut -d' ' -f2-
  )
  if [ "${#OLD[@]}" -gt "$KEEP" ]; then
    for ((i = KEEP; i < ${#OLD[@]}; i++)); do
      echo "  删除旧备份: $(basename "${OLD[$i]}")"
      rm -f -- "${OLD[$i]}"
    done
  else
    echo "  无需清理"
  fi
fi

echo
echo "备份目录大小: $(du -sh "$DEST" 2>/dev/null | awk '{print $1}')"
echo "恢复说明见 references/rollback-and-backup.md"
if [ "$FAILED" -ne 0 ]; then
  echo "[ERROR] 部分备份失败，请检查上面的 WARN" >&2
  exit 6
fi
