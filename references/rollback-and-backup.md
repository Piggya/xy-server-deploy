# 备份、回滚与迁移

核心原则：**没验证过恢复的备份不算备份**。升级、迁移、改配置之前先备份；故障时先回滚再定位。

## 1. 备份范围

| 对象 | 方式 | 说明 |
|---|---|---|
| Compose 文件、`.env`、nginx 配置 | 直接打包 | `.env` 含密码，备份目录 700、文件 600 |
| 命名卷数据 | 临时容器 tar | 应用停止或低峰执行，保证一致性 |
| 绑定目录数据 | `tar` / `rsync` | 同样注意写入一致性 |
| MySQL/PostgreSQL | `mysqldump` / `pg_dumpall` | 逻辑备份，支持单库恢复，优先于卷备份 |
| Redis | `SAVE`/`BGSAVE` + 卷备份 | 开启 AOF 时卷里含 appendonly 文件 |
| 证书 | 打包 `/etc/letsencrypt` 或 Caddy 数据目录 | 私钥敏感 |
| 系统级 | 云盘快照（用户操作） | 整机回滚用，不能替代单库备份 |

## 2. 备份命令

### 配置与凭据

```bash
TS=$(date +%F-%H%M)
mkdir -p /opt/backup && chmod 700 /opt/backup
cd /opt/<service>
tar czf /opt/backup/<service>-config-${TS}.tar.gz \
  docker-compose.yml compose.yml .env conf 2>/dev/null || true
chmod 600 /opt/backup/<service>-config-${TS}.tar.gz
```

### 命名卷

```bash
TS=$(date +%F-%H%M)
docker run --rm \
  -v <volume>:/src:ro \
  -v /opt/backup:/backup \
  alpine:3.20 \
  tar czf /backup/<volume>-${TS}.tar.gz -C /src .
```

恢复到一个**新卷**，验证后再切换：

```bash
docker volume create <volume>-restore
docker run --rm \
  -v <volume>-restore:/dst \
  -v /opt/backup:/backup \
  alpine:3.20 \
  sh -c 'tar xzf /backup/<volume>-<ts>.tar.gz -C /dst'

# 抽查内容
docker run --rm -v <volume>-restore:/dst alpine:3.20 ls -la /dst
```

确认无误后二选一：
- 改 compose 使用 `-restore` 卷（可逆，推荐先这样）；
- 或停机替换原卷（红色操作，需确认备份可用）：

```bash
docker compose down
docker volume rm <volume>
docker volume create <volume>
docker run --rm -v <volume>:/dst -v /opt/backup:/backup alpine:3.20 \
  sh -c 'tar xzf /backup/<volume>-<ts>.tar.gz -C /dst'
docker compose up -d
```

### 数据库

MySQL：

```bash
docker compose exec -T db sh -c \
  'exec mysqldump --all-databases --single-transaction --quick --no-tablespaces -uroot -p"$MYSQL_ROOT_PASSWORD"' \
  > /opt/backup/mysql-$(date +%F-%H%M).sql
```

PostgreSQL：

```bash
docker compose exec -T db sh -c 'exec pg_dumpall -U "$POSTGRES_USER"' \
  > /opt/backup/pg-$(date +%F-%H%M).sql
```

Redis（持久化文件在卷里，先落盘再备份卷）：

```bash
docker compose exec -T redis sh -c \
  'redis-cli -a "$REDIS_PASSWORD" --no-auth-warning SAVE'
```

### 校验

```bash
sha256sum /opt/backup/* > /opt/backup/SHA256SUMS
tar tzf /opt/backup/<file>.tar.gz | head
sha256sum -c /opt/backup/SHA256SUMS
```

迁移/恢复前必须确认备份可读，压缩包非空。

## 3. 应用回滚

### 镜像升级回滚

```bash
cd /opt/<service>
# 1) 记录当前版本
docker compose images
docker inspect <container> -f '{{.Image}}'
# 2) 修改 compose 中的 image 为上一版 tag
# 3) 重建容器（数据卷保留）
docker compose up -d
# 4) 验证
docker compose ps
curl -fsS http://127.0.0.1:<port>/ >/dev/null && echo ok
```

`docker compose up -d` 会重建容器但**保留命名卷**；不要加 `-v`，也不要 `down -v`。

### 配置回滚

配置改坏时：

```bash
cp -a docker-compose.yml.bak.<date> docker-compose.yml
cp -a .env.bak.<date> .env
docker compose up -d --force-recreate
```

所以每次修改配置前先 `cp -a <file> <file>.bak.$(date +%F-%H%M)`。

### 数据回滚

- 逻辑错误（误删表、坏数据）：用最近的 SQL dump 恢复到临时库验证，再决定是否切换。
- 卷损坏：按第 2 节恢复到新卷，改 compose 指向新卷验证，确认后再替换。
- 数据库恢复属于红色操作，需说明会覆盖哪些数据、停机多久。

## 4. 整机级回滚

- 大版本升级、内核升级、Docker 数据目录迁移前，请用户在阿里云控制台打快照。
- 快照回滚会丢失快照之后的写入，必须提前告知。
- 快照不等于逻辑备份：单表误删仍应优先用 dump 恢复。

## 5. 迁移到新服务器

1. 旧机：`scripts/backup.sh` 生成配置、卷、数据库备份。
2. 传输：`scp`/`rsync` 到新机 `/opt/backup`（注意权限 700）。
3. 新机：安装 Docker，创建目录，恢复配置与数据，先绑定临时端口启动。
4. 验证：健康检查、登录、核心功能、数据条数、文件数量。
5. 切换：DNS 解析或云负载均衡指向新机，安全组放行。
6. 观察 24–48 小时后再下线旧机，旧机数据保留到确认无误。

```bash
rsync -avz --progress /opt/backup/ <new-alias>:/opt/backup/
```

## 6. 保留与演练

- 保留：7 份日备份 + 4 份周备份；重要数据再复制到对象存储。
- 命名：`<service>-<type>-YYYY-MM-DD-HHMM`，避免覆盖。
- 每季度做一次恢复演练：恢复到临时目录/新卷，启动一份临时实例验证。
- 记录 RPO（能接受丢多少数据）与 RTO（多久恢复），与用户确认是否匹配业务要求。

## 7. 自动化备份（可选）

用 cron 每天执行 `scripts/backup.sh`：

```cron
# 每天 03:30 备份，保留由脚本或外部策略管理
30 3 * * * /opt/server-deploy/backup.sh --dir /opt/<service> --dest /opt/backup --db mysql:db >> /var/log/deploy-backup.log 2>&1
```

注意：cron 环境的 PATH 可能找不到 docker，脚本内使用绝对路径或在 crontab 里设置 PATH。备份日志不要输出密码。
