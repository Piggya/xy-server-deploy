# 配方：自建应用与监控

通用要求：固定镜像 tag、数据卷、`127.0.0.1` 绑定 + 反代、首次登录立即改默认密码、备份纳入计划。示例中的版本号仅表示结构，部署前换成当前稳定版本并在方案里写明。

## n8n（工作流自动化）

```yaml
services:
  n8n:
    image: n8nio/n8n:1.70.0
    restart: unless-stopped
    env_file: [.env]
    environment:
      N8N_HOST: ${N8N_HOST}
      N8N_PROTOCOL: https
      WEBHOOK_URL: https://${N8N_HOST}/
      N8N_PROXY_HOPS: 1
      GENERIC_TIMEZONE: Asia/Shanghai
      TZ: Asia/Shanghai
      N8N_ENCRYPTION_KEY: ${N8N_ENCRYPTION_KEY:?required}
    volumes:
      - n8n-data:/home/node/.n8n
    ports:
      - "127.0.0.1:5678:5678"
    healthcheck:
      test: ["CMD-SHELL", "wget -qO- http://127.0.0.1:5678/healthz || exit 1"]
      interval: 30s
      timeout: 5s
      retries: 5
      start_period: 40s
    logging:
      driver: json-file
      options: { max-size: "50m", max-file: "3" }

volumes:
  n8n-data:
```

要点：
- `N8N_ENCRYPTION_KEY` 必须备份，丢失后已保存的凭据无法解密。
- Webhook 需要公网可达，必须配反代和 HTTPS，并确认 `WEBHOOK_URL` 正确。
- 默认 SQLite 适合单用户；多人或高负载改用 PostgreSQL（同一 compose 内的 `db` 服务）。
- 反代需支持 WebSocket；长任务注意超时设置。
- 升级前备份卷和数据库。

## Uptime Kuma（可用性监控）

```yaml
services:
  uptime-kuma:
    image: louislam/uptime-kuma:1.23.16
    restart: unless-stopped
    volumes:
      - uptime-data:/app/data
    ports:
      - "127.0.0.1:3001:3001"
    logging:
      driver: json-file
      options: { max-size: "20m", max-file: "3" }

volumes:
  uptime-data:
```

要点：
- 首次访问立即设置管理员账号，不要在公网无认证运行。
- 通过反代加 HTTPS；如放公网，加访问控制（Basic Auth 或仅内网）。
- 监控项至少覆盖：本机所有站点、数据库端口（用 TCP 监控而非暴露端口）、磁盘（用 push 或外部脚本）。
- 告警渠道（邮件/企业微信/Telegram）在设置里配置，测试一次。

## MinIO（对象存储）

```yaml
services:
  minio:
    image: minio/minio:RELEASE.2024-10-13T13-34-11Z
    restart: unless-stopped
    command: server /data --console-address ":9001"
    environment:
      MINIO_ROOT_USER: ${MINIO_ROOT_USER:?required}
      MINIO_ROOT_PASSWORD: ${MINIO_ROOT_PASSWORD:?required}
      MINIO_BROWSER_REDIRECT_URL: https://s3-console.example.com
    volumes:
      - minio-data:/data
    ports:
      - "127.0.0.1:9000:9000"
      - "127.0.0.1:9001:9001"
    healthcheck:
      test: ["CMD-SHELL", "curl -f http://127.0.0.1:9000/minio/health/live || exit 1"]
      interval: 30s
      timeout: 5s
      retries: 3
    logging:
      driver: json-file
      options: { max-size: "50m", max-file: "3" }

volumes:
  minio-data:
```

要点：
- 管理控制台（9001）必须走 HTTPS 反代并加认证，绝不裸奔公网。
- 用户名至少 3 位、密码至少 8 位；用 `openssl rand -base64 24`。
- 单节点单盘没有冗余，重要数据用 `mc mirror` 同步到另一台机器或阿里云 OSS。
- 开启版本控制可防误删；设置生命周期规则控制成本。
- 备份：数据卷 + bucket 配置；恢复前先在测试实例验证。

## Nextcloud（网盘协作）

最小生产结构：app + PostgreSQL + Redis + cron，数据目录与代码目录分离。

```yaml
services:
  app:
    image: nextcloud:29-apache
    restart: unless-stopped
    depends_on:
      db:
        condition: service_healthy
      redis:
        condition: service_started
    environment:
      POSTGRES_HOST: db
      POSTGRES_DB: ${POSTGRES_DB}
      POSTGRES_USER: ${POSTGRES_USER}
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}
      REDIS_HOST: redis
      REDIS_HOST_PASSWORD: ${REDIS_PASSWORD}
      NEXTCLOUD_TRUSTED_DOMAINS: ${NEXTCLOUD_DOMAIN}
      TRUSTED_PROXIES: 172.16.0.0/12
      OVERWRITEPROTOCOL: https
      TZ: Asia/Shanghai
    volumes:
      - nextcloud-app:/var/www/html
      - /opt/nextcloud/data:/var/www/html/data
    ports:
      - "127.0.0.1:8080:80"

  cron:
    image: nextcloud:29-apache
    restart: unless-stopped
    entrypoint: /cron.sh
    volumes:
      - nextcloud-app:/var/www/html
      - /opt/nextcloud/data:/var/www/html/data

  db:
    image: postgres:16-alpine
    restart: unless-stopped
    environment:
      POSTGRES_DB: ${POSTGRES_DB}
      POSTGRES_USER: ${POSTGRES_USER}
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}
    volumes:
      - nextcloud-db:/var/lib/postgresql/data
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U $$POSTGRES_USER -d $$POSTGRES_DB"]
      interval: 10s
      timeout: 5s
      retries: 10

  redis:
    image: redis:7.4-alpine
    restart: unless-stopped
    command: ["redis-server", "/usr/local/etc/redis/redis.conf"]
    volumes:
      - ./conf/redis/redis.conf:/usr/local/etc/redis/redis.conf:ro
      - nextcloud-redis:/data

volumes:
  nextcloud-app:
  nextcloud-db:
  nextcloud-redis:
```

要点：
- 数据目录 `/opt/nextcloud/data` 单独规划容量；备份 = 数据目录 + 数据库 dump + `config.php`。
- Redis 密码写在 `conf/redis/redis.conf`（权限 640），与 `REDIS_HOST_PASSWORD` 保持一致，不要放进 `command` 参数。
- 反代必须传 `X-Forwarded-Proto`，并配置 `TRUSTED_PROXIES` 与 `trusted_domains`，否则登录跳转或资源加载异常。
- 用 cron 容器跑后台任务，不要依赖 AJAX。
- 升级前 `occ maintenance:mode --on`，备份后按版本顺序升级，不能跳大版本。
- 单机部署无高可用，重要数据另做异地备份。

## GitLab CE（重型，先确认资源）

最低建议 4 vCPU / 8GB 内存 / 50GB 磁盘；低于此值向用户说明风险，不要硬上。

```yaml
services:
  gitlab:
    image: gitlab/gitlab-ce:17.4.2-ce.0
    restart: unless-stopped
    hostname: gitlab.example.com
    shm_size: "256m"
    environment:
      GITLAB_OMNIBUS_CONFIG: |
        external_url 'https://gitlab.example.com'
        gitlab_rails['gitlab_shell_ssh_port'] = 2222
        nginx['listen_port'] = 80
        nginx['listen_https'] = false
    ports:
      - "127.0.0.1:8081:80"
      - "2222:22"
    volumes:
      - gitlab-config:/etc/gitlab
      - gitlab-logs:/var/log/gitlab
      - gitlab-data:/var/opt/gitlab
```

要点：
- 宿主机 22 端口已被 SSH 占用，容器 SSH 映射到 2222；克隆地址会带端口，需告知用户。若只在网页/HTTPS 使用 Git，可移除 `2222:22` 映射；需要公网 SSH 克隆时，安全组单独放行 2222 并尽量限制源 IP。
- TLS 建议在外层反代终止；若 GitLab 自己终止，需要挂证书并开 443。
- 首次 root 密码在 `/etc/gitlab/initial_root_password`，24 小时后自动删除，登录后立即修改。
- 备份：`gitlab-backup create`，同时备份 `/etc/gitlab/gitlab.rb` 和 `/etc/gitlab/gitlab-secrets.json`（缺 secrets 无法恢复）。
- 升级不能跳版本，按官方 upgrade path 逐级升级；每次升级前备份。
- 内存不足会导致 502，监控 `free -m` 与容器内存。

## 通用交付清单（这类应用）

- [ ] 镜像 tag 固定，未使用 `:latest`
- [ ] 数据卷/数据目录已规划，容量足够
- [ ] 仅监听 `127.0.0.1`，公网经反代 + HTTPS
- [ ] 管理员密码强随机，首次登录已修改默认账号
- [ ] 反向代理 WebSocket、上传大小、超时配置正确
- [ ] 备份已执行并验证可读
- [ ] 升级路径和回滚命令已知
- [ ] 监控与告警已添加
- [ ] 用户已知晓许可证/资源消耗（GitLab、Nextcloud 等）
