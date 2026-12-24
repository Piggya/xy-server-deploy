# 配方：数据库与中间件

原则：**数据库不暴露公网**。宿主机只绑 `127.0.0.1`，应用通过 compose 网络用服务名访问，本地管理走 SSH 隧道。所有密码从 `.env` 读取，不写进 compose、不写进命令行。

## 资源建议

| 服务 | 内存 | 磁盘 | 说明 |
|---|---|---|---|
| MySQL 8 | ≥1GB（buffer pool 按内存 25–40%） | ≥20GB | 数据目录独立盘更佳 |
| PostgreSQL 16 | ≥512MB | ≥20GB | `shared_buffers` 从 25% 内存起 |
| Redis 7 | 按数据集大小，留 2 倍余量 | 小 | 设 `maxmemory` 防打满 |

## MySQL 8

`docker-compose.yml`：

```yaml
services:
  db:
    image: mysql:8.4
    restart: unless-stopped
    env_file: [.env]
    environment:
      MYSQL_ROOT_PASSWORD: ${MYSQL_ROOT_PASSWORD:?required}
      MYSQL_DATABASE: ${MYSQL_DATABASE:-app}
      MYSQL_USER: ${MYSQL_USER:-app}
      MYSQL_PASSWORD: ${MYSQL_PASSWORD:?required}
      TZ: Asia/Shanghai
    command:
      - --character-set-server=utf8mb4
      - --collation-server=utf8mb4_0900_ai_ci
      - --innodb-buffer-pool-size=512M
      - --max-connections=200
      - --default-time-zone=+08:00
    volumes:
      - mysql-data:/var/lib/mysql
    ports:
      - "127.0.0.1:3306:3306"
    healthcheck:
      test: ["CMD-SHELL", "mysqladmin ping -h 127.0.0.1 -uroot -p\"$$MYSQL_ROOT_PASSWORD\" --silent"]
      interval: 10s
      timeout: 5s
      retries: 10
      start_period: 40s
    logging:
      driver: json-file
      options: { max-size: "50m", max-file: "3" }

volumes:
  mysql-data:
```

要点：
- 8.4 与 8.0 的认证插件、默认参数有差异；已有 8.0 数据目录不要直接用 8.4 镜像启动，先 dump 再升级。
- `ports` 只为本地管理保留，应用连接用 `db:3306`。
- 备份：`mysqldump --single-transaction --no-tablespaces`，详见 `references/rollback-and-backup.md`。
- 应用连接串示例：`mysql://app:<password>@db:3306/app?charset=utf8mb4`（密码放应用 `.env`）。

## PostgreSQL 16

```yaml
services:
  db:
    image: postgres:16-alpine
    restart: unless-stopped
    environment:
      POSTGRES_DB: ${POSTGRES_DB:-app}
      POSTGRES_USER: ${POSTGRES_USER:?required}
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD:?required}
      TZ: Asia/Shanghai
    command:
      - postgres
      - -c
      - shared_buffers=256MB
      - -c
      - max_connections=100
      - -c
      - timezone=Asia/Shanghai
    volumes:
      - pg-data:/var/lib/postgresql/data
    ports:
      - "127.0.0.1:5432:5432"
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U $$POSTGRES_USER -d $$POSTGRES_DB"]
      interval: 10s
      timeout: 5s
      retries: 10
      start_period: 30s
    logging:
      driver: json-file
      options: { max-size: "50m", max-file: "3" }

volumes:
  pg-data:
```

要点：
- 大版本升级不能直接用新镜像挂旧数据目录，必须 dump/restore 或 `pg_upgrade`；跨大版本前先备份。
- `postgres:16-alpine` 的数据目录是 `/var/lib/postgresql/data`；更高版本镜像目录结构有变化，升级前查官方说明。
- 备份：`pg_dumpall -U "$POSTGRES_USER"`，单库可用 `pg_dump`。

## Redis 7

密码放配置文件，不放在 `command` 里（`docker inspect` 会暴露命令参数）：

`conf/redis/redis.conf`（权限 640，属主为容器运行用户，官方镜像通常 uid 999）：

```conf
appendonly yes
appendfsync everysec
requirepass <用 openssl rand -base64 24 生成>
maxmemory 512mb
maxmemory-policy allkeys-lru
save 900 1
```

```yaml
services:
  redis:
    image: redis:7.4-alpine
    restart: unless-stopped
    command: ["redis-server", "/usr/local/etc/redis/redis.conf"]
    volumes:
      - ./conf/redis/redis.conf:/usr/local/etc/redis/redis.conf:ro
      - redis-data:/data
    ports:
      - "127.0.0.1:6379:6379"
    healthcheck:
      test: ["CMD-SHELL", "redis-cli -a \"$$(awk '/^requirepass /{print $2}' /usr/local/etc/redis/redis.conf)\" --no-auth-warning ping | grep -q PONG"]
      interval: 10s
      timeout: 5s
      retries: 5
    logging:
      driver: json-file
      options: { max-size: "50m", max-file: "3" }

volumes:
  redis-data:
```

如果健康检查命令过于依赖文本解析，可改为不需要认证的 `redis-cli ping`（会返回 NOAUTH 但进程存活），或用 `env_file` 提供 `REDIS_PASSWORD` 后直接引用变量。

要点：
- `appendonly yes` 提供持久化，卷里含 `appendonlydir`；备份卷前先 `SAVE`。
- `maxmemory-policy allkeys-lru` 适合缓存；作为队列/数据库使用时不要用 LRU，改用 `noeviction` 并监控内存。
- 不要开 `protected-mode no`；不要暴露公网；Redis 未授权访问是最常见入侵入口之一。

## 本地访问：SSH 隧道（代替开放端口）

```bash
ssh -N -L 13306:127.0.0.1:3306 <alias>   # MySQL
ssh -N -L 15432:127.0.0.1:5432 <alias>   # PostgreSQL
ssh -N -L 16379:127.0.0.1:6379 <alias>   # Redis
```

本地客户端连 `127.0.0.1:13306` 等端口即可，不修改云安全组。

## 与应用编排

把应用和数据库放同一个自定义网络（compose 默认），应用用服务名连接；不要给数据库加 `ports` 除非确实需要本机管理。

```yaml
services:
  app:
    image: example/app:1.2.3
    depends_on:
      db:
        condition: service_healthy
    environment:
      DATABASE_URL: postgres://${POSTGRES_USER}:${POSTGRES_PASSWORD}@db:5432/${POSTGRES_DB}
```

注意：`environment` 里的密码同样会出现在 `docker inspect`。生产更稳妥的做法是让应用读取 `env_file` 或 secrets 文件，而不是在 compose 中展开变量。

## 上线检查

- [ ] `ports` 前缀是 `127.0.0.1`
- [ ] 安全组未放行 3306/5432/6379
- [ ] 密码随机生成、`.env` 600、未提交 git
- [ ] 数据卷/数据目录已规划容量
- [ ] 备份命令已执行并验证可读
- [ ] 健康检查为 healthy
- [ ] 时区与字符集正确（`utf8mb4` / UTF8）
- [ ] 监控磁盘与连接数

## 常见问题

| 现象 | 原因 | 处理 |
|---|---|---|
| 应用连不上 `db` | 不在同一网络或数据库未就绪 | 加 `depends_on: condition: service_healthy`，检查网络 |
| `Access denied` | 密码含特殊字符未转义 | 用 URL 编码或改短随机密码 |
| 中文乱码 | 字符集/collation 不对 | MySQL 用 `utf8mb4`，Postgres 确认编码 UTF8 |
| 时间差 8 小时 | 容器时区 | 设 `TZ=Asia/Shanghai`，MySQL 另设 `default-time-zone` |
| 磁盘持续增长 | binlog/慢日志/AOF | 配置 `expire_logs_days`、日志轮转、监控卷大小 |
| 升级后起不来 | 数据目录版本不兼容 | 回滚镜像，dump 后按官方升级路径迁移 |
