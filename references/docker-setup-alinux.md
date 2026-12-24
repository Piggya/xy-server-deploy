# 阿里云 Linux 安装 Docker 与基础配置

目标系统：阿里云 Linux 3（RHEL 8 兼容，dnf，kernel 5.10；cgroup 版本以 `docker info` 为准，实测存在 v1 与 v2 两种）。阿里云 Linux 2 为 CentOS 7 系，已停止主流维护，新部署优先迁移到 3。

所有变更类命令属于黄色操作，执行后向用户汇报；修改 `daemon.json` 后重启 Docker 会影响已有容器，属于红色操作，需确认。

## 1. 探测现状

```bash
cat /etc/os-release
command -v docker && docker --version
docker compose version 2>/dev/null
systemctl is-active docker
```

三种情况：
- 已有 Docker 且 `docker compose version` 正常：跳到第 4 节校验配置。
- 已有 Docker 但只有 `docker-compose` v1：安装 `docker-compose-plugin` 后统一用 `docker compose`。
- 未安装：继续第 2 节。

## 2. 安装 Docker Engine 与 Compose 插件

优先使用发行版仓库：

```bash
sudo dnf install -y docker docker-compose-plugin
```

注意：部分发行版仓库的 `docker` 包可能是 `podman-docker` 别名。安装后确认 `docker --version` 显示 Docker Engine，且 `docker compose version` 可用；否则改用下面的 docker-ce 源。

若仓库没有对应包，使用阿里云 docker-ce 镜像源：

```bash
sudo dnf install -y dnf-plugins-core
sudo dnf config-manager --add-repo https://mirrors.aliyun.com/docker-ce/linux/centos/docker-ce.repo
# 关键：阿里云 Linux 3 的 releasever 是 3，而 docker-ce 仓库按 centos/8 组织，
# 不替换会 404。阿里云 Linux 2 则替换为 7。
sudo sed -i 's/\$releasever/8/g' /etc/yum.repos.d/docker-ce.repo
sudo dnf makecache
sudo dnf install -y docker-ce docker-ce-cli containerd.io docker-compose-plugin
```

若仍失败，先向用户报告错误原文。把 `curl -fsSL https://get.docker.com | bash` 作为最后手段，执行前必须确认（外部脚本属于供应链风险）。

Compose 插件单独缺失时，可安装官方独立二进制（先核对发布页的 SHA256）：

```bash
sudo mkdir -p /usr/local/lib/docker/cli-plugins
sudo curl -fL -o /usr/local/lib/docker/cli-plugins/docker-compose \
  https://github.com/docker/compose/releases/latest/download/docker-compose-linux-x86_64
sudo chmod +x /usr/local/lib/docker/cli-plugins/docker-compose
docker compose version
```

ARM 机器把 `x86_64` 换成 `aarch64`。

启动并设置开机自启：

```bash
sudo systemctl enable --now docker
docker version
docker compose version
```

## 3. 验证

```bash
docker run --rm hello-world
```

拉取失败先看第 5 节镜像加速，不要反复重试。

## 4. daemon.json 基础配置

编辑 `/etc/docker/daemon.json`（修改前备份，重启 Docker 需确认）：

```json
{
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "50m",
    "max-file": "3"
  },
  "live-restore": true,
  "registry-mirrors": ["https://<你的加速器地址>.mirror.aliyuncs.com"]
}
```

- 日志轮转必须有，否则容器日志会把磁盘写满。
- `live-restore` 让 Docker 重启时容器继续运行；它是针对"生效后的重启"的，已有业务容器的机器修改后仍需重启一次 Docker 才能启用（红色操作）。
- `registry-mirrors` 使用阿里云容器镜像服务控制台分配的**个人加速地址**，不要抄别人的。第三方公共镜像站（如 docker.1ms.run）可以应急，但可用性和内容新鲜度不可控，不要长期依赖；生产镜像固定版本与 digest。
- 磁盘紧张时用 `"data-root": "/data/docker"` 迁移数据目录（红色操作）。

校验并生效：

```bash
sudo python3 -m json.tool /etc/docker/daemon.json >/dev/null && echo json-ok
sudo systemctl restart docker
docker info --format '{{.DockerRootDir}} {{.Driver}} cgroup={{.CgroupVersion}}'
```

## 5. 拉镜像失败的排查顺序

1. DNS：`getent hosts registry-1.docker.io`，失败先修 `/etc/resolv.conf` 或 systemd-resolved。
2. 出网：`curl -I https://registry-1.docker.io/v2/`，超时是网络/安全组出方向问题。
3. 限流：报 `429`/`toomanyrequests` 时配置阿里云加速器或登录镜像仓库。
4. 证书/时间：报 `x509` 先看 `timedatectl`。
5. 磁盘：报 `no space left on device` 转 `troubleshooting.md`。

## 6. 防火墙与云安全组

```bash
sudo firewall-cmd --permanent --add-service=http
sudo firewall-cmd --permanent --add-service=https
sudo firewall-cmd --reload
sudo firewall-cmd --list-services
```

**必须向用户强调**：Docker 发布端口（`ports:`）会绕过 firewalld。公网隔离靠三层：

1. 容器只绑定 `127.0.0.1`，由反代对外；
2. 阿里云安全组只放行 22（限源 IP）、80、443；
3. 确需限制 Docker 发布端口时，在 `DOCKER-USER` 链加规则（红色操作，注意顺序）。

云安全组规则由用户在控制台操作，Agent 不索要 AK/SK。输出格式示例：

| 方向 | 协议 | 端口 | 源/目的 | 说明 |
|---|---|---|---|---|
| 入方向 | TCP | 22 | 用户固定公网 IP/32 | SSH，不要 0.0.0.0/0 |
| 入方向 | TCP | 80 | 0.0.0.0/0 | HTTP 跳转/证书签发 |
| 入方向 | TCP | 443 | 0.0.0.0/0 | HTTPS |
| 入方向 | 其他 | 全部 | 拒绝 | 数据库、面板、Docker API 不放行 |

### 面板主机（宝塔 / 1Panel）

- 面板可能自己管理 Docker 或应用，`docker system prune -a --volumes` 会删掉面板应用的数据卷。
- `IN_BT` 链由面板防火墙维护，直接改 firewalld 可能不生效，或在面板重启后被覆盖；改规则前先确认接管者。
- 面板管理端口、phpMyAdmin（888）、FTP（21）不要直接暴露公网。
- 新服务只绑 `127.0.0.1`，由面板站点反代，不要抢 80/443。

## 7. SELinux

```bash
getenforce
```

- Enforcing 时，绑定挂载加 `:z`（共享）或 `:Z`（独占）：`-v /opt/app/data:/data:Z`。
- 仍被拒时查 `sudo ausearch -m avc -ts recent`，按最小权限加策略。
- 禁止 `setenforce 0` 或改 `/etc/selinux/config` 来"解决"权限问题。

## 8. 非 root 使用 Docker

把部署用户加入 docker 组：

```bash
sudo usermod -aG docker <user>
# 重新登录后生效
```

必须说明：**docker 组等价于 root**，能挂载宿主机根目录。生产环境更稳妥的是 rootless Docker 或对该用户限制 sudo 范围；无论哪种，不要把不可信用户加入 docker 组。

## 9. 常用校验命令

```bash
docker info
docker compose version
docker system df
systemctl is-enabled docker
docker info --format '{{json .RegistryConfig.Mirrors}}'
```
