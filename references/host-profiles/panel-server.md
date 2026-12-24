# 主机档案：panel-server

> 本文件含主机拓扑，对外分发 Skill 前删除整个 `host-profiles/` 目录。
> 快照时间：2026-10-28。环境会变化，执行前仍以 `probe.sh` 实测为准。

## 基本信息

| 项 | 值 |
|---|---|
| SSH 别名 | `panel-server` |
| 公网 IP | 139.224.119.136 |
| 主机名 | iZuf64p0725o92spqspdm1Z |
| 系统 | Alibaba Cloud Linux 3.2104 U12 (OpenAnolis)，kernel 5.10.134-19.1.al8，x86_64 |
| 规格 | 2 vCPU / 1.8GB 内存 / 1GB swap（已用约 665MB） |
| 磁盘 | 40GB，`/` 使用 48%，剩余约 20GB |
| Docker | 26.1.3，Compose v2.27.0，overlay2，cgroup v1，root=`/var/lib/docker` |
| 守护进程 | `live-restore=false`；日志 10m×3；使用第三方 registry mirrors |
| 防火墙 | firewalld active + 宝塔 `IN_BT` 链 |
| SELinux | Disabled |
| 时间 | chrony 已同步，Asia/Shanghai |
| 面板 | 宝塔 BT-Panel，管理端口 33219 |

## 已有服务（不改动清单）

| 服务 | 位置 | 端口 | 说明 |
|---|---|---|---|
| 宝塔 nginx | 主机 | 80 / 443 / 888 | 站点入口，不能停 |
| 宝塔面板 | 主机 | 33219 | 公网可达（风险项） |
| MySQL | 主机进程 | 3306，全地址监听 | 安全组当前挡住外网，配置无 bind-address |
| Halo | 主机 Java | 8090 | 公网可达，RSS 约 520MB |
| token-panel | `/opt/token-panel` | 127.0.0.1:8010 | compose 项目 `token-panel` |
| fafa-wxpub | `/opt/apps/wxpub/app/fafa-wxpub` | 8765 | compose 项目，公网监听但安全组挡住 |
| frps | `/www/dk_project/dk_app/frps/frps_HyHs` | 7000 / 7500 / 40443 / 40800 | 7000 公网可达 |
| RustDesk hbbs/hbbr | Docker | 21115-21119 | 公网可达，业务依赖 |
| pure-ftpd / rpcbind | 主机 | 21 / 111 | 安全组当前挡住 |

## 部署约束

1. 80/443/888 归宝塔，不要启动容器 nginx 抢端口；新站点在面板建反代到 `127.0.0.1:<port>`。
2. `systemctl restart docker`、对其他项目执行 `docker compose down`、任何 `prune` 都要先确认；5 个业务容器会受影响。
3. 可用内存约 600MB，swap 已用 665MB：只部署轻量服务（n8n、Uptime Kuma 级别），禁止 GitLab/Nextcloud。
4. MySQL 是主机进程，改 `bind-address` 或重启 MySQL 属于红色操作；先确认 Halo/面板如何连接。
5. 防火墙以宝塔 `IN_BT` 为准，改 firewalld 可能不生效或被覆盖。
6. 私钥放在 Skill 的 `keys/`（用户数据区），已登记于 `keys/hosts.conf`；该目录不进分发包、升级不覆盖，备份见 `keys/README.md`。

## 待处理风险（2026-10-28）

- 33219 面板公网可达：限制源 IP，开启面板 SSL 与二次验证。
- 8090 Halo 公网可达：确认是否必须，否则在安全组收敛。
- 3306 全地址监听：目前仅靠安全组，建议绑定 `127.0.0.1`。
- 第三方镜像加速器：建议换成阿里云个人加速器，生产镜像固定 digest。
- `live-restore=false`：重启 Docker 前必须确认影响。
- 部分镜像使用 `:latest` / `stable`：逐步固定版本，升级前备份。
