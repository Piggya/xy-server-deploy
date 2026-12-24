# 配方：反向代理与 HTTPS

适用：把容器内的应用安全地暴露到公网，统一处理 TLS、域名、WebSocket、上传大小。

## 方案选择

| 场景 | 方案 |
|---|---|
| 新部署，想要自动 HTTPS、配置最少 | Caddy（推荐） |
| 已有 nginx 或需要复杂规则 | nginx + certbot |
| 前面已有阿里云 SLB/CDN 终止 TLS | 内层 nginx 只监听 80，注意回源头和真实 IP |

## 面板主机（宝塔 / 1Panel）

面板已占用 80/443 时，不要启动容器 nginx，也不要停面板 nginx。正确做法：

1. 容器端口只绑 `127.0.0.1:<port>`（compose 写 `"127.0.0.1:8080:80"`）。
2. 宝塔：网站 → 添加站点（填域名）→ 设置 → 反向代理 → 目标 `http://127.0.0.1:8080`，按需开启 WebSocket。
3. 1Panel：网站 → 创建网站 → 反向代理 → 上游 `127.0.0.1:8080`。
4. 证书在面板申请和续期，不要同时跑容器 certbot/Caddy 抢 80。
5. 面板防火墙与云安全组只放行 80/443，容器端口不开公网。
6. 修改面板 vhost 前备份，`nginx -t` 通过后再重载；面板保存配置时可能覆盖手改内容。

容器内 nginx 方案只适用于 80/443 空闲的纯净机，或容器 nginx 绑高端口再由面板反代。

## 方案 A：Caddy 自动 HTTPS

`docker-compose.yml`：

```yaml
services:
  caddy:
    image: caddy:2.8-alpine
    restart: unless-stopped
    ports:
      - "80:80"
      - "443:443"
      - "443:443/udp"
    volumes:
      - ./Caddyfile:/etc/caddy/Caddyfile:ro
      - caddy-data:/data
      - caddy-config:/config
    logging:
      driver: json-file
      options: { max-size: "50m", max-file: "3" }

volumes:
  caddy-data:
  caddy-config:
```

`Caddyfile`：

```
example.com {
    encode gzip zstd
    reverse_proxy app:3000
}
```

要点：
- 域名 A/AAAA 记录必须指向本机，80/443 在云安全组放行。
- Caddy 自动申请和续期证书，数据在 `caddy-data` 卷，**必须备份**。
- 应用容器与 Caddy 在同一 compose 网络，直接写服务名。
- 需要限制上传大小：`request_body { max_size 100MB }`。

## 方案 B：nginx + certbot

`docker-compose.yml`（片段）：

```yaml
services:
  nginx:
    image: nginx:1.27-alpine
    restart: unless-stopped
    depends_on:
      app:
        condition: service_healthy
    ports:
      - "80:80"
      - "443:443"
    volumes:
      - ./conf/nginx:/etc/nginx/conf.d:ro
      - ./conf/certs:/etc/nginx/certs:ro
      - certbot-www:/var/www/certbot
      - certbot-conf:/etc/letsencrypt:ro
    healthcheck:
      test: ["CMD-SHELL", "wget -qO- http://127.0.0.1/ >/dev/null || exit 1"]
      interval: 30s
      timeout: 5s
      retries: 3

  certbot:
    image: certbot/certbot:v2.11.0
    restart: unless-stopped
    volumes:
      - certbot-www:/var/www/certbot
      - certbot-conf:/etc/letsencrypt
    entrypoint: /bin/sh -c 'trap exit TERM; while :; do certbot renew --webroot -w /var/www/certbot --quiet; sleep 12h & wait $${!}; done'

volumes:
  certbot-www:
  certbot-conf:
```

首次签发（黄色操作）：

```bash
docker compose run --rm --entrypoint certbot certbot certonly --webroot \
  -w /var/www/certbot -d example.com --email you@example.com --agree-tos --no-eff-email
```

续期由 certbot 容器自动执行；续期成功后需要重载 nginx（可用 `docker compose exec nginx nginx -s reload` 的 cron，或改由 Caddy 托管证书）。

配置模板见 `assets/nginx/site.conf.template`，直接复制到 `conf/nginx/site.conf` 后替换域名和上游。

## nginx 关键配置说明

```nginx
map $http_upgrade $connection_upgrade {
    default upgrade;
    ''      close;
}

server {
    listen 80;
    server_name example.com;
    client_max_body_size 50m;
    server_tokens off;

    location / {
        proxy_pass http://app:3000;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $connection_upgrade;
        proxy_read_timeout 300s;
    }
}
```

- `proxy_pass http://app:3000;` 不带路径：原样转发 URI；带 `/` 会截掉匹配前缀，注意区别。
- WebSocket 需要 `Upgrade`/`Connection` 头；SSE/流式接口加 `proxy_buffering off;`。
- 上传报 413：调 `client_max_body_size`，同时检查应用自身限制。
- 应用频繁重建导致 502：nginx 启动时缓存了上游 IP。可在 server 内加 `resolver 127.0.0.11 valid=10s ipv6=off;` 并用变量形式 `set $upstream app:3000; proxy_pass http://$upstream;`。
- 反向代理后应用看到的都是容器 IP：确认应用信任代理头，或只在 nginx 层做访问控制。

## HTTPS 检查

```bash
curl -I http://example.com
curl -I https://example.com
docker compose exec nginx nginx -t
echo | openssl s_client -servername example.com -connect example.com:443 2>/dev/null | openssl x509 -noout -dates -subject
```

- 80 应 301/308 跳转 443。
- HSTS 在 HTTPS 稳定后再加：`add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;`
- 证书续期必须验证：`certbot renew --dry-run` 或看 Caddy 日志。

## 安全加固

```nginx
# 管理路径加 Basic Auth（先生成 htpasswd）
location /admin/ {
    auth_basic "restricted";
    auth_basic_user_file /etc/nginx/.htpasswd;
    proxy_pass http://app:3000;
}

# 限速（http 级定义 zone）
limit_req_zone $binary_remote_addr zone=api:10m rate=10r/s;
location /api/ {
    limit_req zone=api burst=20 nodelay;
    proxy_pass http://app:3000;
}
```

- 不把 `/metrics`、`/debug`、`/actuator` 暴露公网。
- 隐藏版本号、关闭目录列表、限制请求方法。
- 真实客户端 IP：阿里云 SLB 场景看 `X-Forwarded-For` 第一段，并只信任 SLB 网段。
