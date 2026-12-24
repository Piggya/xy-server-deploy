# 环境探测与判读

`scripts/probe.sh` 只读运行，输出用于形成"环境画像"。不要跳过这一步直接写部署命令。

## 输出分区与判读

| 分区 | 关注点 | 判读 |
|---|---|---|
| 操作系统 | `/etc/os-release` 的 ID/PRETTY_NAME | 阿里云 Linux 2（CentOS 7 系，yum，cgroup v1，已停止主流维护）与阿里云 Linux 3（RHEL 8 系，dnf，cgroup v2，kernel 5.10）安装命令不同；新部署优先 3 |
| 资源 | CPU、内存、`df -hT`、inode | 磁盘使用率 ≥80% 或 inode ≥80% 先清理再加服务；小内存机器不要上 GitLab 这类重应用 |
| Docker | 版本、Compose、storage driver、cgroup、data-root | 区分 `docker compose`（v2 插件）与 `docker-compose`（v1）；v1 不再维护，优先 v2 |
| 服务状态 | docker、firewalld、chronyd、sshd | Docker 未 enable 时重启后服务不会自启；chronyd 未同步会导致 TLS、数据库、日志时间异常 |
| 防火墙 | firewalld 区域、ufw、iptables INPUT / DOCKER-USER | 记住：Docker 发布的端口绕过 firewalld，真实公网边界是云安全组 |
| SELinux | `getenforce` | Enforcing 时绑定挂载要加 `:z`/`:Z`，不要改成 disabled |
| 监听端口 | `ss -tulpn` | 找出 80/443 占用者（可能是宝塔、旧 nginx），以及误暴露的 3306/6379/2375 |
| 公网监听告警 | `0.0.0.0:*` / `[::]:*` | 非 22/80/443 的公网监听都要核查，尤其是数据库和管理面板 |
| 时间/DNS | timedatectl、`getent hosts` | DNS 失败会导致拉镜像、证书签发、依赖安装全部失败 |
| 目录/权限 | `/opt`、`/var/lib/docker`、sudo | `/var/lib/docker` 在根分区且根分区很小时，先规划数据盘 |

## 公网端口风险分级

`ss -ltn` 只说明本机监听，是否真的能从公网访问取决于云安全组和主机防火墙。对可疑端口从外部实测（`nc -zv <IP> <port>` 或 bash `/dev/tcp`），不要只看监听。

| 端口 | 服务 | 处理 |
|---|---|---|
| 3306 / 5432 / 6379 / 27017 / 1433 / 9200 / 11211 | 数据库、缓存、搜索 | 绑 `127.0.0.1`，绝不放公网；已暴露先查安全组 |
| 8888 / 33219 / 888 / 8443 | 宝塔、1Panel、phpMyAdmin、管理面板 | 限制源 IP、开面板 SSL、强密码与二次验证 |
| 21 / 23 / 111 | FTP、Telnet、rpcbind | 优先关闭；FTP 改 SFTP |
| 2375 / 2376 | Docker API | 绝不暴露，等价于 root |
| 7000 / 21115-21119 / 40443 等 | frp、RustDesk 等业务 | 确认业务确实需要后保留，尽量限制源 IP |

## 常见判读结论

**已有旧 nginx / 宝塔 / 1Panel 占用 80/443**
不要直接停掉。先确认现有站点、证书和配置文件位置：
- 检测到 `BT-Panel`、`/www/server/panel`、`IN_BT` 链，说明是宝塔主机；站点配置在 `/www/server/panel/vhost/nginx/`。
- 检测到 `1panel`、`/opt/1panel`，站点与证书由 1Panel 管理。
- 新服务让容器只绑 `127.0.0.1:<port>`，在面板里新增站点并反代；不要启动容器 nginx 去抢 80/443。
- 面板本身的管理端口（8888/33219 等）不应直接暴露公网，建议限制源 IP 或只走内网。
- 停面板 nginx、覆盖 vhost、重启 Docker 都属于红色操作。

**已有运行中的容器**
`docker ps -a` 全量记录名称、镜像、端口、restart 策略。任何 `prune`、`down`、网络删除都可能影响它们。把现有容器清单写进方案，交付时说明未改动项。

**磁盘可用空间**
- 小服务（反代、n8n、Uptime Kuma）：≥5GB
- 数据库：≥20GB，且数据目录独立于系统盘更佳
- MinIO/Nextcloud/GitLab：按数据量预留，至少 2 倍于当前数据

**内存**
- 1GB：仅反代、轻量单服务，必须限制容器内存
- 2GB：Nginx + 应用 + 小型数据库
- 4GB：Nextcloud、n8n + PostgreSQL
- 8GB+：GitLab，低于此值不建议部署

**SELinux Enforcing**
保持 Enforcing。绑定挂载加 `:z`（多容器共享）或 `:Z`（独占）；若仍被拒，查 `ausearch -m avc -ts recent`，按策略放行，不要 `setenforce 0`。

**SELinux Disabled**
运行多年的业务机常见 Disabled。不要在生产机上贸然开启，先评估应用、面板、数据库的兼容性并安排维护窗口；新机器可以启用并验证。Skill 的 `:z` 建议只适用于 Enforcing 的主机。

**cgroup 版本**
不要把阿里云 Linux 3 当作一定使用 cgroup v2：实测存在 `cgroup=1` 的主机（内核参数或镜像配置导致）。以 `docker info` 为准记录实际版本；切换 cgroup 版本属于红色操作，需要维护窗口和回滚方案。

**live-restore**
`LiveRestoreEnabled=false` 时，`systemctl restart docker` 会停掉所有容器。已有业务容器的主机上，重启 Docker 前必须确认影响并得到同意；建议在维护窗口开启 `live-restore`（改 `daemon.json` 后重启一次，属于红色操作）。

**swap 与内存压力**
`free -m` 的 available 才是可用内存；swap 已使用 >256MB 说明内存吃紧。1.8GB 内存的机器上再叠加 Java 应用、数据库和监控，很容易触发 OOM，重型应用一律先评估。

**时间未同步**
`timedatectl set-ntp true`，确认 `NTPSynchronized=yes` 后再签证书、跑数据库。

**Docker 数据目录在系统盘**
`docker info` 的 `root=` 显示数据目录。磁盘紧张时迁移到数据盘属于红色操作：停 Docker、`rsync -aHAX` 迁移、在 `daemon.json` 设 `data-root`、启动并逐容器验证。

## 探测后必须回答的问题

1. 系统版本与包管理器是什么？
2. Docker 是否安装、是否运行、Compose 是 v1 还是 v2？
3. 80/443 是否被占用？现有 Web 服务是什么？
4. 是否有正在运行的容器不能被影响？
5. 磁盘、内存余量是否满足目标服务？
6. firewalld、SELinux、云安全组当前状态如何？
7. 时间与 DNS 是否正常？

这七个问题没有答案前，不进入部署阶段。
