# 安全基线

部署完成不等于交付完成。以下清单按"账号 → 网络 → 数据 → 容器 → 证书 → 运维"组织，红色项需用户确认后执行。

> 私钥统一存放在 Skill 的 `keys/`（用户数据区），只读引用、不进分发包；导入、登记、轮换见 `references/key-management.md`。

## 1. 账号与 SSH

目标：只允许密钥登录，日常不用 root。

```bash
# 1) 创建部署用户并配置密钥（在用户本机执行公钥上传）
sudo useradd -m -s /bin/bash deploy
sudo mkdir -p /home/deploy/.ssh && sudo chmod 700 /home/deploy/.ssh
# 将用户的公钥写入 /home/deploy/.ssh/authorized_keys，权限 600
sudo chown -R deploy:deploy /home/deploy/.ssh
sudo chmod 600 /home/deploy/.ssh/authorized_keys

# 2) 授予有限 sudo（按需）
echo 'deploy ALL=(ALL) ALL' | sudo tee /etc/sudoers.d/deploy
sudo chmod 440 /etc/sudoers.d/deploy
sudo visudo -c
```

SSH 加固（RHEL 8 / 阿里云 Linux 3 的 `sshd_config` 默认含 `Include /etc/ssh/sshd_config.d/*.conf`；无 Include 时直接编辑主文件并先备份）：

```bash
sudo cp -a /etc/ssh/sshd_config /etc/ssh/sshd_config.bak.$(date +%F)
sudo tee /etc/ssh/sshd_config.d/99-hardening.conf >/dev/null <<'EOF'
PermitRootLogin prohibit-password
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
MaxAuthTries 3
ClientAliveInterval 300
ClientAliveCountMax 2
X11Forwarding no
EOF
sudo sshd -t && echo config-ok
```

**防锁死流程（必须遵守）**：
1. 先确认新用户密钥能登录，再关闭密码登录。
2. 保留当前 SSH 会话不退出。
3. `sudo systemctl reload sshd`。
4. 另开一个终端用新用户登录验证。
5. 成功后才关闭旧会话；失败则从旧会话恢复备份并 reload。

可选：`fail2ban` 限制爆破，或安全组把 22 端口限制到固定源 IP。

## 2. 网络与端口

- 云安全组只放行：22（限源 IP）、80、443。数据库、Redis、管理面板一律不放行。
- 容器默认绑定 `127.0.0.1`：

```yaml
ports:
  - "127.0.0.1:8080:80"   # 正确：仅本机，由反代对外
  # - "8080:80"           # 错误：0.0.0.0，公网可直接访问
```

- 容器间通信用 `expose` + 自定义网络，不发布到宿主机。
- 需要本机连数据库时用 SSH 隧道，不开放端口：

```bash
ssh -L 13306:127.0.0.1:3306 <alias>
```

- **Docker 绕过 firewalld**。确需用 iptables 限制 Docker 发布端口时，在 `DOCKER-USER` 链操作（红色操作）：

```bash
sudo iptables -I DOCKER-USER -i eth0 -p tcp --dport 5432 -j DROP
sudo iptables -S DOCKER-USER
```

注意规则顺序和持久化（`iptables-services` 或 firewalld direct 规则），重启后可能丢失；最可靠的边界仍是云安全组。

## 2.1 面板主机（宝塔 / 1Panel）

- 面板管理端口（如 8888、33219）限制到固定管理 IP，开启面板 SSL 与二次验证，强密码；不要 0.0.0.0/0 开放。
- 关闭或限制 phpMyAdmin（888）、FTP（21）、rpcbind（111）；文件传输用 SFTP。
- MySQL/Redis 若只被本机应用使用，绑定 `127.0.0.1`；公网数据库仅靠安全组挡住是不够的。
- 防火墙以面板 `IN_BT` 链为准时，不要同时改 firewalld 制造两套规则；改前备份，改后在面板和 iptables 两侧核对。
- 面板站点配置（`/www/server/panel/vhost/nginx/`）修改前备份；不要在容器里另起 nginx 抢 80/443。
- 面板的 Docker/应用商店数据卷同样需要备份；`prune -a --volumes` 可能直接删掉面板应用数据。
- 面板主机通常 `live-restore=false`，`systemctl restart docker` 会停掉全部业务容器，属于红色操作。

## 3. 凭据与密钥

- 服务密码用 `openssl rand -base64 24` 生成，写入 `/opt/<service>/.env`，`chmod 600`，属主为部署用户。
- 不在命令行传密码：`docker run -e DB_PASS=xxx`、`mysql -pxxx` 会留在 shell history、进程列表和 `docker inspect` 里。
- 优先用 `env_file` 或 Docker secrets；`docker compose config` 会把 `.env` 明文打印出来，不要把它贴到公开渠道。
- `.env` 不提交 git；仓库里只放 `.env.example`。
- 交付时只告诉用户文件位置和读取命令，不在聊天、日志、部署记录里写明文。
- 备份目录 `chmod 700`，备份文件包含凭据，按敏感数据处理。
- 人员变动、疑似泄露时轮换：数据库密码、应用密钥、API Token、SSH 密钥。

## 4. 容器安全

```yaml
services:
  app:
    image: registry.example.com/app:1.2.3      # 固定版本，不用 :latest
    restart: unless-stopped
    user: "1000:1000"                           # 非 root
    read_only: true                             # 只读根文件系统（按需）
    tmpfs: ["/tmp"]
    cap_drop: ["ALL"]
    cap_add: ["NET_BIND_SERVICE"]               # 只加必要的
    security_opt: ["no-new-privileges:true"]
    pids_limit: 200
    mem_limit: 512m
    cpus: 1.0
    logging:
      driver: json-file
      options: { max-size: "50m", max-file: "3" }
    healthcheck:
      test: ["CMD-SHELL", "wget -qO- http://127.0.0.1:3000/health || exit 1"]
      interval: 30s
      timeout: 5s
      retries: 3
      start_period: 30s
```

禁止项：
- `privileged: true`（红色操作，必须有明确理由）
- 挂载 `/var/run/docker.sock`（等价于给容器 root）
- `network_mode: host`（红色操作）
- 生产使用 `:latest`
- 容器内 root + 可写根文件系统 + 公网端口同时出现

镜像来源：优先官方镜像或可信仓库；核对镜像名拼写（供应链抢注）；有条件时固定 digest。

## 5. TLS 与域名

- 优先 Caddy（自动申请续期）或 certbot；域名必须已解析到本机公网 IP。
- 签发前确认 80 端口可达（HTTP-01），或改用 DNS-01。
- 生效后：80 跳转 443、HSTS（确认 HTTPS 稳定后再开）、TLS 1.2+。
- 续期检查：`sudo certbot renew --dry-run`；Caddy 查看日志确认续期。
- 证书文件纳入备份；私钥权限 600。
- 阿里云负载均衡/ CDN 终止 TLS 时，回源协议与 `X-Forwarded-Proto` 要正确，否则应用会误判为 HTTP。

## 6. 更新与补丁

```bash
sudo dnf updateinfo list security
sudo dnf update --security   # 若仓库支持；否则按 updateinfo 结果选择性更新
```

- 内核、Docker、数据库大版本升级属于红色操作：先备份、约维护窗口、准备回滚。
- 容器镜像定期更新，更新前记录当前 digest，更新后验证，保留上一版。
- 不要在生产直接 `dnf upgrade -y` 全量升级。

## 7. 日志与审计

- Docker 日志轮转（见容器配置），避免写满磁盘。
- journald 限制：`/etc/systemd/journald.conf` 设 `SystemMaxUse=500M`，重启 journald（黄色）。
- 记录每次部署：`~/.deploy-records/` 或用户指定目录。
- 监控：Uptime Kuma 或云监控，至少覆盖 HTTP 可用性、磁盘、内存、容器重启。
- 关键操作留痕：谁在何时改了什么，回滚命令是什么。

## 8. 备份

- 有状态数据必须有备份，且**实际恢复验证过一次**。
- 备份与源数据不在同一块盘；重要数据异地/对象存储留存。
- 备份包含：数据卷、数据库 dump、compose 文件、`.env`、反代配置、证书。
- 保留策略：至少 7 天日备份 + 4 周周备份。
- 详见 `references/rollback-and-backup.md`。

## 9. 上线前检查清单

- [ ] SSH 密钥登录可用，密码登录已关闭，旧会话已验证
- [ ] 云安全组只放行 22（限源）、80、443
- [ ] 面板/管理端口已限制源 IP，开启 SSL 与二次验证
- [ ] 已确认防火墙规则由 firewalld 还是面板 `IN_BT` 接管
- [ ] 已知重启 Docker 的影响（`live-restore` 状态与运行中容器数）
- [ ] 数据库/Redis/面板未监听 `0.0.0.0`
- [ ] `.env` 权限 600，密码非弱口令，未出现在日志/记录/聊天
- [ ] 镜像固定版本，容器非特权，有资源限制和日志轮转
- [ ] healthcheck 已配置且实际为 healthy
- [ ] restart 策略为 `unless-stopped`
- [ ] HTTPS 正常，证书可自动续期
- [ ] 数据目录明确，备份已生成并验证可读
- [ ] 回滚命令已写入交付报告
- [ ] 磁盘余量 ≥20%，内存余量可支撑峰值
- [ ] 时间同步正常，时区正确（`Asia/Shanghai`）
- [ ] 监控项已添加（至少 HTTP + 磁盘）
- [ ] 部署记录已生成
- [ ] 用户已知晓需要自己在控制台完成的动作

## 10. 明确拒绝的做法

- `chmod 777`、`chown -R root:root` 图省事
- 永久关闭 SELinux 或防火墙
- 把 MySQL/Redis/Docker API 暴露到公网
- 管理面板使用默认密码或免认证
- 在 compose 文件里硬编码密码并提交仓库
- 用 `:latest` + 自动 pull 作为"升级策略"
- 来源不明的 `curl | bash`
- 为跑通服务而关闭鉴权、CORS 全开、关闭 TLS 校验

## 11. 疑似入侵时的处置

1. 用云安全组立即收紧入口（用户操作），不要先删容器。
2. 保留现场：`docker ps -a`、`docker logs`、`journalctl`、`last`、`ss -tupn`，导出后再操作。
3. 云控制台打快照（用户操作），便于取证和回滚。
4. 轮换所有凭据与 SSH 密钥。
5. 排查计划任务、`authorized_keys`、systemd 服务、镜像来源。
6. 清理并重建不可信容器，不要只删进程。
7. 复盘暴露路径，补齐安全组与端口绑定。
