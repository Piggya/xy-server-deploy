# 故障排查手册

原则：**先取证，再动手**。优先看容器状态、日志、退出码、磁盘、时间；不要连续盲目重试；不要用关闭安全机制的方式绕过问题。

## 快速取证命令

```bash
docker ps -a --format 'table {{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}'
docker compose ps
docker compose logs --tail=100 <service>
docker inspect -f '{{.State.Status}} exit={{.State.ExitCode}} restarts={{.RestartCount}}' <container>
journalctl -u docker --since '30 min ago' --no-pager
df -hT; df -i; free -m; timedatectl
ss -ltnp
dmesg -T | tail -50
```

## 1. SSH 连不上

| 现象 | 排查 | 处理 |
|---|---|---|
| `Connection timed out` | 云安全组、本机出网、IP 是否正确 | 让用户在控制台检查 22 端口规则和源 IP；不要先改 sshd |
| `Connection refused` | sshd 是否运行、端口是否被改 | 用云控制台 VNC 登录查 `systemctl status sshd`、`ss -ltnp | grep :22` |
| `Permission denied (publickey)` | 用户名、密钥、权限 | `ssh -v` 看用了哪把钥匙；`~/.ssh` 700、`authorized_keys` 600、属主正确 |
| `Host key verification failed` | 重装过系统或中间人 | **不要直接删 known_hosts**；让用户在控制台核对指纹后再更新 |
| 改配置后失联 | 加固步骤出错 | 用云控制台进入，恢复 `sshd_config.bak.*`，`sshd -t` 后 reload |

## 2. Docker 命令异常

**`permission denied ... docker.sock`**
用户不在 docker 组。`sudo usermod -aG docker <user>` 后重新登录（不是 `source`）。注意 docker 组等价 root。

**`Cannot connect to the Docker daemon`**
```bash
systemctl status docker
journalctl -u docker -n 100 --no-pager
```
常见原因：`daemon.json` 语法错误、磁盘满、数据目录权限、网络地址池耗尽。先备份再改配置。

**Docker 启动失败且日志有 `failed to start daemon: ... no space left on device`**
见第 6 节磁盘清理。

## 3. 镜像拉取失败

| 错误 | 原因 | 处理 |
|---|---|---|
| `TLS handshake timeout` / `i/o timeout` | 出网受限、DNS、代理 | `curl -I https://registry-1.docker.io/v2/`；检查 DNS 和出方向安全组 |
| `429 Too Many Requests` | Docker Hub 限流 | 配置阿里云镜像加速器，或登录仓库 |
| `x509: certificate ... expired` | 时间漂移 | `timedatectl`，`timedatectl set-ntp true` |
| `manifest unknown` | tag 不存在或拼错 | 核对版本号；不要用不存在的 tag |
| `no matching manifest for linux/amd64` | 架构不匹配 | 换多架构镜像或 `platform: linux/amd64` |

## 4. 端口问题

**`Bind for 0.0.0.0:8080 failed: port is already allocated`**
```bash
ss -ltnp | grep ':8080'
docker ps --format '{{.Names}} {{.Ports}}' | grep 8080
```
换端口或停掉占用者（红色操作，先确认占用者归属）。

**容器起来了但外网访问不了**
1. 本机 `curl -I http://127.0.0.1:<port>` 是否通？
2. `ss -ltnp` 看监听地址是 `127.0.0.1` 还是 `0.0.0.0`。
3. 绑定 `127.0.0.1` 时外网必然不通——设计如此，走反代。
4. 云安全组是否放行。
5. firewalld 是否放行（但注意 Docker 发布端口会绕过它）。

**firewalld 没开放却能从公网访问**
Docker 的 DNAT 规则在 firewalld 之前生效。立即把端口改为 `127.0.0.1` 绑定，并在云安全组收紧。

## 5. 容器启动即退出 / 反复重启

看退出码：

| 退出码 | 含义 | 常见原因 |
|---|---|---|
| 0 | 正常结束 | 前台进程跑完就退；应用需要常驻进程或 `tty` |
| 1 | 应用错误 | 配置错误、连不上数据库、缺环境变量 |
| 126 | 无法执行 | 入口脚本无执行权限、CRLF 换行 |
| 127 | 命令不存在 | entrypoint 写错、镜像里没有该命令 |
| 137 | 被 SIGKILL | OOM、`docker stop` 超时、外部 kill |
| 139 | 段错误 | 二进制/架构不兼容、依赖库问题 |
| 143 | SIGTERM | 被正常停止 |

```bash
docker compose logs --tail=200 <service>
docker inspect <container> --format '{{json .State}}' | python3 -m json.tool
```

反复重启时先 `docker compose stop <service>` 止血（黄色），保留日志再排查。

## 6. 磁盘写满

```bash
df -hT
docker system df
journalctl --disk-usage
du -xh /var/lib/docker 2>/dev/null | sort -h | tail -20
```

安全清理顺序：
1. 清理容器日志（先确认日志轮转已配置）。
2. `journalctl --vacuum-size=200M`（黄色）。
3. `docker image prune`（仅悬空镜像，黄色）。
4. `docker builder prune`（黄色）。
5. `docker system prune -a --volumes`：**红色**，会删除未使用镜像/网络/卷，必须先确认没有需要保留的数据。

`df` 有空间但报 `no space left on device`：查 inode（`df -i`）和已删除但仍被进程占用的文件（`lsof +L1`）。

## 7. 内存不足 / OOM

```bash
free -m
dmesg -T | grep -i 'killed process'
docker inspect <c> -f '{{.State.OOMKilled}}'
```

处理：给容器设 `mem_limit`，降低并发/缓存，增加 swap（谨慎）或升配。不要靠重启掩盖。

## 8. 权限与 SELinux

**绑定挂载报 `Permission denied`**
- `ls -ld <dir>` 与容器内 UID 是否匹配；用 `user:` 指定 UID 或 `chown` 目录（红色）。
- SELinux：`getenforce`；`ls -Z <dir>`；挂载加 `:z`/`:Z`。
- 查拒绝记录：`ausearch -m avc -ts recent`。
- 不要 `chmod 777`，不要关 SELinux。

**容器内无法写文件**
根文件系统 `read_only: true` 时，需要写的位置用 `tmpfs` 或命名卷。

## 9. 网络与 DNS

```bash
docker exec -it <c> cat /etc/resolv.conf
docker exec -it <c> getent hosts <domain>
docker network inspect <network>
```

- 容器间用服务名互访，必须在同一自定义网络（compose 默认创建）。
- 容器访问宿主机服务：`extra_hosts: ["host.docker.internal:host-gateway"]`，然后用该域名；不要为此改成 host 网络。
- DNS 失败可在 `daemon.json` 配 `"dns": ["223.5.5.5", "119.29.29.29"]`（改配置需确认重启 Docker）。

## 10. 时间不同步

```bash
timedatectl
chronyc tracking
```

时间漂移会导致 TLS 校验失败、JWT 失效、数据库主从异常、日志顺序错乱。`timedatectl set-ntp true` 并确认 `NTPSynchronized=yes`。

## 11. Compose 相关问题

| 现象 | 处理 |
|---|---|
| `version is obsolete` 警告 | 删除顶层 `version:`，Compose v2 不需要 |
| `docker-compose: command not found` | 用 `docker compose`（v2 插件），或安装 `docker-compose-plugin` |
| `The "X" variable is not set` | 检查 `.env` 与 shell 环境；变量在 compose 中需 `${VAR}` |
| 改了 `.env` 不生效 | `docker compose up -d --force-recreate`（黄色） |
| 容器名冲突 | 检查残留容器或 `COMPOSE_PROJECT_NAME` |
| 健康检查一直 starting | 应用启动慢，调大 `start_period`；或健康检查命令本身不存在 |

## 12. 健康检查失败但应用正常

镜像里可能没有 `curl`/`wget`。改用应用自带命令、`nc -z` 或安装工具；不要删除健康检查来"变绿"。

## 13. HTTPS / 证书失败

1. 域名是否解析到本机公网 IP（含错误的 AAAA 记录）。
2. 80/443 是否被占用或被安全组拦截。
3. HTTP-01 需要 80 可达；否则用 DNS-01。
4. 查签发日志：`certbot certificates`、`journalctl -u certbot`、Caddy 日志。
5. 触发速率限制时等待或使用备用域名。
6. 反向代理后仍报混合内容：确认 `X-Forwarded-Proto` 和应用的可信代理配置。

## 14. 文件格式与编码

**`bad interpreter: /bin/bash^M`**
Windows 上传的脚本带 CRLF：`sed -i 's/\r$//' <file>`，或 `dos2unix`，或保持仓库 `.gitattributes` 为 LF。

**中文乱码 / 时区错误**
容器设置 `TZ=Asia/Shanghai`，数据库字符集 `utf8mb4`，日志与终端编码一致。

## 15. 升级后服务异常

1. 立即回滚到上一版镜像 tag（`references/rollback-and-backup.md`）。
2. 保留失败容器日志：`docker logs <old-container> > /tmp/fail.log`。
3. 对比 compose 与 `.env` 变更。
4. 查数据库迁移日志（很多应用启动时自动迁移，失败后需要恢复备份）。
5. 不要直接删除数据卷重来。

## 16. 面板主机与环境差异

| 现象 | 原因 | 处理 |
|---|---|---|
| 启动 nginx 容器报 80/443 被占用 | 宝塔/1Panel 的 nginx 已监听 | 容器只绑 `127.0.0.1`，在面板建站点反代 |
| 改了 firewalld 不生效或重启后失效 | 规则由面板 `IN_BT` 链接管 | 在面板防火墙修改，并在 iptables 侧核对 |
| 重启 Docker 后所有业务容器消失 | `live-restore=false` | 重启前确认影响、安排窗口；不要在有业务时随手 restart |
| 面板应用数据丢失 | 执行过 `prune -a --volumes` | 从备份恢复；面板机禁止盲目 prune |
| 拉到的镜像版本偏旧 | 第三方加速器缓存/同步延迟 | 固定 digest，优先阿里云个人加速器 |
| 应用要求 cgroup v1，而主机是 v2（或相反） | 内核参数/镜像差异 | 升级应用或基础镜像；不要为单个应用改整机 cgroup |

宝塔的站点配置在 `/www/server/panel/vhost/nginx/`，修改前备份并在面板里重载；直接改文件后记得核对面板是否会在下次保存时覆盖。

## 17. 升级前自查

- [ ] 当前镜像 tag/digest 已记录
- [ ] 数据卷与数据库已备份，且验证可读
- [ ] 旧 compose 与 `.env` 已另存
- [ ] 有维护窗口和回滚命令
- [ ] 升级后验证项已列出（健康、登录、核心功能、日志）
