---
name: xy-server-deploy
description: 通过 SSH 登录用户自己的 Linux 服务器（优先阿里云 Linux / RHEL 系）部署、升级、迁移与排障 Docker Compose 服务。当用户说“帮我在服务器上部署 X”“登录我的服务器把 nginx、数据库、n8n 跑起来”“服务挂了帮我看看”“给它加个反向代理和 HTTPS”时使用。内置只读环境探测、危险操作确认门禁、备份回滚、安全基线（云安全组与 firewalld、端口暴露、凭据、容器权限）和常见故障处置流程。不用于未授权主机、批量扫描、压测或挖矿类任务。
---

# 服务器部署与运维

把用户自己的 Linux 服务器作为目标机，通过 SSH 完成「探测 → 方案 → 准备 → 预检 → 部署 → 验证 → 交付」。默认使用 Docker Compose，目标是：部署可复现、变更可回滚、暴露面最小、故障有据可查。

## 密钥使用强制约束（所有 AI）

任何 AI（主 Agent、子 Agent、自动化流程）使用本 Skill 时，对 `keys/` 只有一种权限：**把路径交给 `ssh`，不把内容带进上下文**。以下为强制要求，违反任一条即停止并告知用户。

| 允许 | 禁止 |
|---|---|
| 读 `keys/hosts.conf`、`keys/README.md`、`ls -l` 看权限 | 用 `cat`/`head`/`grep`/`xxd`/`base64`/编辑器/文件读取工具打开私钥 |
| 运行 `setup-key.sh` 导入、校验、登记（脚本内部检查格式，不回显） | 复制、移动、改名、删除私钥，或在 `keys/` 外生成副本（含 `/tmp`、`~/.ssh`、项目目录） |
| `ssh -i keys/<key>` 或 `ssh <alias>` | 把私钥内容写入记忆、笔记、任务、日志、部署记录、报告、Issue/PR、聊天 |
| 展示公钥与 SHA256 指纹 | 把内容作为命令参数、环境变量、heredoc、Docker secret 传递 |
| 用户明确要求时备份到用户指定路径 | 上传到模型/服务/网盘，加入检索索引、向量库、备份包、git |

补充要求：

- **私钥只由 `ssh` 进程读取**；"只读"不是"读完不保存"，而是 Agent 根本不读取内容。
- **用户粘贴私钥即视为泄露**：不重复、不写入文件、不存入记忆；提示改用文件路径，并建议轮换。
- **子 Agent 只接收路径**，不接收内容；不把 `keys/` 纳入检索或摘要。
- **不做隐式备份**：`keys/` 的备份由用户执行或明确指定位置；升级时不得把密钥复制到 `/tmp` 后忘记删除。
- **出错时**只报告路径、错误码和 `ssh` 输出；`ssh` 不会打印私钥。
- **凭据扫描脚本例外**：仅做存在性/格式判断，不输出内容、不保留副本。

## 适用与不适用

适用：
- 在自有服务器上部署 Web 站点、反向代理、数据库/中间件、自建应用（n8n、MinIO、Nextcloud、Uptime Kuma 等）
- 升级、迁移、加 HTTPS、排查容器故障
- 单台或多台服务器，系统以阿里云 Linux / RHEL 系为主

不适用：
- 云控制台操作（安全组、快照、RAM）：给出精确建议，由用户在控制台执行，不索要云 API 密钥
- 未授权主机、批量扫描、压测、挖矿：直接拒绝
- Kubernetes 集群编排：超出本 Skill 范围，先与用户确认是否另建流程

## 先判断主机形态

探测后先归类，形态不同，部署方式完全不同：

| 形态 | 特征 | 策略 |
|---|---|---|
| 纯净机 | 80/443 空闲，无面板，无业务容器 | 按标准流程，由容器 nginx/Caddy 对外 |
| 面板机（宝塔 / 1Panel） | 80/443/888 被面板 nginx 占用，存在 `BT-Panel` / `1panel` 进程或 `/www/server/panel`，`IN_BT` 链 | 不抢 80/443；在面板里建站点并反代到 `127.0.0.1:<port>`；证书、防火墙优先走面板 |
| 已有业务机 | 有运行中的容器、数据库、代理、计划任务 | 先列"不改动清单"；重启 Docker、`prune`、改防火墙必须单独确认 |

面板机上禁止擅自：停面板 nginx、覆盖 `/www/server/panel/vhost`、`docker system prune`、`systemctl restart docker`、改面板端口或安全入口。

低内存主机（可用内存 < 1GB，或 swap 已大量使用）只部署轻量服务；GitLab、Nextcloud 等重型应用先向用户说明资源不足。

## 十条铁律

1. **先探测，后动手。** 环境结论必须有探测输出支撑，不按假设写命令。
2. **凭据只进 `keys/`。** 私钥统一存放于 Skill 根目录的 `keys/`（用户数据区），由用户提供或 Agent 用 `scripts/setup-key.sh` 导入；Agent 只引用路径，**不读取、不回显、不复制私钥内容**到日志/聊天/命令行/容器，具体要求见上节「密钥使用强制约束」。`keys/` 不入 git、不进分发包、升级不覆盖；服务密码放 `.env`（`chmod 600`）或 Docker secrets。细节见 `references/key-management.md`。
3. **一切可回滚。** 升级前备份数据卷与配置，镜像固定版本号，保留上一版 tag 和旧 compose 文件。
4. **危险操作先确认。** 按门禁表分级；红色操作必须说明「命令 + 影响 + 回滚方式」并等待用户明确同意。
5. **最小暴露面。** 容器端口默认绑定 `127.0.0.1`，公网只经反向代理开放 80/443；数据库、Redis、管理面板绝不直接暴露公网。
6. **Docker 会绕过 firewalld。** 只要 `ports:` 发布了端口，firewalld 拦不住；公网隔离靠「绑定 127.0.0.1 + 云安全组 + 反向代理」。宝塔/1Panel 主机上，防火墙常由面板的 `IN_BT` 链接管，改 firewalld 前先确认规则实际由谁生效。
7. **数据落地到宿主机可见位置。** 用命名卷或 `/opt/<service>/data` 绑定目录，并在交付前完成一次可验证的备份。
8. **不猜、不硬修。** 同一命令连续失败 3 次即停止，收集日志与状态后报告；不靠关闭安全机制让程序跑起来。
9. **先回滚，再定位。** 故障时优先恢复到上一个可用版本，保留现场日志后再分析根因。
10. **每次变更留痕。** 写入部署记录（目录、镜像 digest、变更内容、回滚命令），交付时给完整报告。

## 连接与执行规范

```bash
# 连接测试：非交互、快速失败，避免卡在密码提示
ssh -o BatchMode=yes -o ConnectTimeout=10 <alias> 'hostname; id; cat /etc/os-release | head -3'
```

- 主机别名来自用户本机 `~/.ssh/config`；密钥统一放在 Skill 的 `keys/`。接单先查 `keys/hosts.conf`（`bash scripts/setup-key.sh --list`），没有匹配项再向用户要别名、IP、用户名和**密钥文件**，不要索要密码。
- 新密钥用 `scripts/setup-key.sh --import ... --write-ssh-config --test` 导入并登记；私钥只读路径，禁止 `cat`、回显或复制内容。
- 首次连接核对主机指纹，让用户确认后再继续；不要长期使用 `StrictHostKeyChecking=no`。
- 远程执行优先「scp 脚本 → 远端执行」，避免超长 heredoc 被引号、换行或 shell 展开破坏。
- 本地是 Windows/Git Bash：上传脚本后先执行 `sed -i 's/\r$//' <file>`，否则会报 `bad interpreter: /bin/bash^M`。
- 需要交互式 sudo 时用 `ssh -t <alias> 'sudo ...'` 由用户输入密码，不回显、不记录密码。
- 只读命令可批量并行；变更命令串行执行，每步检查退出码。
- 脚本统一 `set -euo pipefail`，变量加引号，禁止 `rm -rf $VAR` 这类未加保护的写法。

## 密钥目录 `keys/`

`keys/` 是**使用者数据区**：安装后由用户或 Agent 放入私钥，Skill 更新与打包都不写入、不覆盖、不上传。

```bash
bash scripts/setup-key.sh --list                    # 查已登记主机
bash scripts/setup-key.sh --alias panel-server --host <IP> --user root \
  --key panel-server_ed25519 --import <私钥路径> --write-ssh-config --test
```

- 登记表 `keys/hosts.conf`：`别名|主机|端口|用户|密钥文件|备注`
- 每台主机一把独立密钥，文件名 `<别名>_ed25519`；目录 700、私钥 600
- 带口令的密钥无法用于 Agent 非交互连接，请用户提供无口令专用密钥
- 私钥只读路径：不进容器、不进备份包、不进 git、不贴进对话
- 升级：解压覆盖，不要删除整个 Skill 目录；升级前先备份 `keys/`

完整流程（导入、指纹核对、轮换、吊销、丢失处理、分发）见 `references/key-management.md`。

## 标准工作流

### Phase 0 接单确认

先确认六项，缺一项就在方案里写明假设：

| 项 | 说明 |
|---|---|
| 主机 | 先查 `keys/hosts.conf` 是否有别名；没有则记录 SSH 别名、公网 IP、系统版本、密钥来源 |
| 目标 | 部署什么、版本要求、是否已有旧实例 |
| 访问 | 域名、端口、是否公网可访问、是否需要 HTTPS |
| 数据 | 是否已有数据、重要性、可接受的丢失范围 |
| 时间 | 可接受的停机窗口 |
| 约束 | 备案、端口限制、内网访问、合规要求 |

### Phase 1 只读探测

```bash
scp scripts/probe.sh <alias>:/tmp/probe.sh
ssh <alias> 'sed -i "s/\r$//" /tmp/probe.sh; bash /tmp/probe.sh'
```

输出应覆盖：系统与内核、CPU/内存/磁盘/swap、Docker 与 Compose 版本、cgroup 版本、`LiveRestoreEnabled`、compose 项目清单、firewalld/ufw/SELinux、防火墙实际接管者（firewalld 还是 `IN_BT`）、控制面板、已监听端口、已有容器与卷、时间同步、DNS。

特别记录三类高风险事实：80/443 的占用者；对公网监听的高危端口（3306/5432/6379/8888/33219/21/111/2375）；可用内存与 swap 使用量。`probe.sh` 只做读取，可直接执行。

### Phase 2 方案与门禁

给用户一张方案表，再逐条列出将执行的操作及分级：

| 项 | 内容 |
|---|---|
| 组件与镜像 | 固定 tag，例如 `nginx:1.27-alpine`，不用 `:latest` |
| 端口与暴露 | 容器 `127.0.0.1:<port>`，公网经反代 80/443 |
| 数据目录 | `/opt/<service>/data` 或命名卷 |
| 备份策略 | 备份位置、频率、恢复命令 |
| 云安全组 | 协议/端口/源 IP，明确写出需要用户在控制台放行的规则 |
| 现有服务（不改动） | 已有容器、站点、数据库、面板、计划任务清单，逐项声明不触碰 |
| 风险点 | 资源不足、端口冲突、SELinux、数据迁移、停机时长 |
| 回滚方式 | 旧镜像 tag、旧 compose 文件位置、数据恢复步骤 |

### Phase 3 环境准备

1. 按 `references/docker-setup-alinux.md` 安装或校验 Docker 与 Compose。
2. 建目录：`/opt/<service>/{data,conf,backup}`，属主为部署用户。
3. 生成密码：`openssl rand -base64 24`，写入 `.env` 后 `chmod 600`；不要把密码回显到聊天或日志。
4. 从 `assets/compose-template/` 与 `assets/nginx/` 复制模板，按方案修改镜像、端口、数据路径。
5. 面板机不要用容器 nginx 抢 80/443：容器只绑 `127.0.0.1`，在面板里添加站点并反代；证书在面板申请。参考 `references/recipes/nginx-reverse-proxy.md` 的"面板主机"一节。
6. 需要公网访问时，先加反代和 HTTPS，再开放云安全组。

### Phase 4 预检

```bash
scp scripts/preflight.sh <alias>:/tmp/preflight.sh
ssh <alias> 'sed -i "s/\r$//" /tmp/preflight.sh; bash /tmp/preflight.sh --dir /opt/<service> --ports 80,443'
```

ERROR 必须解决后再部署；WARN 逐条向用户说明取舍。

### Phase 5 部署

```bash
scp scripts/deploy.sh <alias>:/tmp/deploy.sh

# 默认演练：只做校验并打印将执行的命令
ssh <alias> 'sed -i "s/\r$//" /tmp/deploy.sh; bash /tmp/deploy.sh --dir /opt/<service>'

# 确认后执行
ssh <alias> 'bash /tmp/deploy.sh --dir /opt/<service> --apply --health-url http://127.0.0.1:<port>/'
```

脚本负责：记录变更前状态 → 拉镜像 → `up -d` → 等待健康 → 失败时打印日志与回滚命令 → 写部署记录。它不会执行 `prune`、`down -v` 或任何删除操作。

### Phase 6 验证

- 容器：全部 `running`，带 healthcheck 的为 `healthy`
- 端口：`ss -ltnp` 只监听预期地址，公网服务不应出现 `0.0.0.0:3306` 这类监听
- 应用：本机 `curl -fsS -o /dev/null -w '%{http_code}'` 返回预期状态码
- 日志：`docker compose logs --tail=50` 无持续报错
- 资源：磁盘、内存、容器重启次数
- 自启：`docker inspect -f '{{.HostConfig.RestartPolicy.Name}}' <container>` 为 `unless-stopped`
- 外网：请用户从外部访问，或给出安全组放行步骤

### Phase 7 交付报告

按文末模板输出。报告里只写凭据文件位置和读取方法，不写明文密码。

## 危险操作门禁

**绿色（只读，直接执行）**：`ls`、`cat`、`df`、`free`、`ss`、`docker ps/logs/inspect/stats`、`systemctl status`、`dnf info/list`、`curl` 本机、`docker compose config`。

**黄色（可执行，事后汇报）**：安装软件包、创建目录、拉取镜像、新增配置文件、启动或更新容器、生成随机密码、修改日志轮转、本机连通性测试。

**红色（先确认，说明命令+影响+回滚）**：
- 删除与覆盖：`rm`、`mv` 覆盖、`docker compose down -v`、`docker system prune`、`docker volume rm`、删除备份、清空目录
- 安全配置：`sshd_config`、firewalld/ufw/iptables、SELinux 开关、用户与 sudoers、云安全组
- 生命周期：`reboot`、`shutdown`、`dnf upgrade`、内核或驱动升级、停止关键服务
- 数据：数据库 drop/restore/覆盖导入、格式化/分区/挂载、递归 `chmod`/`chown`、迁移数据目录
- 权限升级：`privileged: true`、挂载 `/var/run/docker.sock`、`network_mode: host`
- 执行外部代码：`curl | bash`、来源不明的二进制
- 凭据：重置密码、轮换密钥、修改 `authorized_keys`

确认话术必须包含四项，并等待用户明确回复「确认/继续/可以」；「你看着办」「应该没事」不算确认：

```
将执行：<完整命令>
影响：<会改变或删除什么，影响哪些服务>
回滚：<如何恢复>
影响范围：<主机 / 容器 / 数据 / 用户可见性>
```

**绝对禁止**：写入挖矿、扫描、爆破程序；为图省事关掉 SELinux 或防火墙；`chmod 777`；在命令行传密码（会出现在 `docker inspect`、shell history、进程列表里）；把密钥或 `.env` 提交到 git；对未授权主机操作。

## 安全基线摘要

完整清单见 `references/security-baseline.md`，核心项：

- SSH 只允许密钥登录；改配置前先验证新会话可登录，保留当前会话不退出
- 部署用户使用 `sudo`，不用 root 日常操作；注意 docker 组等价于 root
- 云安全组只放行 22（限源 IP）、80、443；其余端口一律关闭
- 有状态服务只监听 `127.0.0.1`；管理面板加认证或仅内网
- 容器：非 root 运行、`cap_drop`、`no-new-privileges`、资源限制、日志轮转
- TLS：优先 Caddy 自动证书或 certbot；证书到期前告警
- 变更前备份，变更后验证；备份要实际恢复一次，否则不算备份

## 故障处理

原则：先收集证据（`docker ps -a`、`docker logs`、`journalctl`、`df -h`、`dmesg`），再匹配已知模式；不要连续盲目重试。常见问题与处置见 `references/troubleshooting.md`，覆盖镜像拉取失败、端口占用、容器反复重启、SELinux 权限、磁盘写满、OOM、DNS、时间漂移、证书失败、Compose 版本差异。

同一命令失败 3 次即停止，向用户报告已尝试的操作、错误原文和下一步建议。

## 资源索引

| 文件 | 何时读 |
|---|---|
| `references/environment-probe.md` | 解读探测输出、判断发行版差异 |
| `references/docker-setup-alinux.md` | 阿里云 Linux 安装 Docker、镜像加速、cgroup/SELinux 注意项 |
| `references/security-baseline.md` | 部署前加固、上线前安全检查 |
| `references/safety-gates.md` | 拿不准某条命令是否危险时 |
| `references/troubleshooting.md` | 部署失败或服务异常时 |
| `references/rollback-and-backup.md` | 升级前、故障恢复、数据迁移 |
| `references/key-management.md` | 密钥导入、主机登记、指纹核对、轮换吊销、升级分发 |
| `references/recipes/nginx-reverse-proxy.md` | 配反向代理、HTTPS、WebSocket |
| `references/recipes/database-stack.md` | 部署 MySQL/PostgreSQL/Redis |
| `references/recipes/selfhosted-apps.md` | 部署 n8n、MinIO、Nextcloud、Uptime Kuma、GitLab |
| `scripts/probe.sh` | Phase 1 只读探测 |
| `scripts/preflight.sh` | Phase 4 部署前检查 |
| `scripts/deploy.sh` | Phase 5 部署与健康等待 |
| `scripts/backup.sh` | 备份卷、配置与数据库 |
| `scripts/setup-key.sh` | 导入密钥、登记 `hosts.conf`、写 SSH 别名、连接测试 |
| `scripts/package-skill.py` | 安全打包：排除 `keys/` 与主机档案并扫描私钥 |
| `scripts/check-no-secrets.sh` | 凭据检查；`--dist` 为分发包严格模式 |
| `keys/hosts.conf` | 已登记主机与密钥文件（用户数据，只读引用） |
| `assets/keys-template/` | 新建 `keys/` 时的 README 与登记表模板 |
| `references/host-profiles/` | 已登记主机的环境快照与约束；本地保留，打包脚本自动排除 |
| `assets/compose-template/` | 新服务 compose 骨架 |
| `assets/nginx/site.conf.template` | 反代站点配置骨架 |

## 分发与保密

- `keys/` 是用户数据区：使用者或 Agent 放入私钥，Skill 只读路径；打包、升级都不写入、不上传、不覆盖。
- 分发包一律用 `python3 scripts/package-skill.py`（自动排除 `keys/`、`references/host-profiles/`、`dist/`，写 zip 前扫描私钥）；**不要直接压缩整个目录**。
- 本地自检 `bash scripts/check-no-secrets.sh`；分发包复核 `bash scripts/check-no-secrets.sh --dist`。
- 升级用解压覆盖，不要先删除整个 Skill 目录；升级前 `cp -a keys /tmp/keys-backup-$(date +%F)`。
- `references/host-profiles/` 含主机拓扑，打包脚本默认排除。
- 交付报告与对话中只写凭据位置（如 `keys/panel-server_ed25519`），不写明文或私钥内容。

## 交付报告模板

```markdown
## 部署完成报告

- 主机：<alias>（<公网IP>）/ <系统版本>
- 服务：<名称>，镜像 <image:tag>
- 访问：https://<domain>（或 http://<IP>:<端口>）
- 数据：/opt/<service>/data（命名卷 <volume>）
- 配置：/opt/<service>/docker-compose.yml、.env（权限 600）
- 凭据：密码保存在 .env（权限 600），请通过 SSH 登录后查看，勿粘贴到公开渠道
- 自启：restart=unless-stopped，Docker 已 enable
- 备份：<路径>；恢复步骤见 references/rollback-and-backup.md
- 回滚：cd /opt/<service> && 改回 <old-tag> && docker compose up -d
- 需要你操作：阿里云安全组放行 TCP <端口>（源 <IP 范围>）；域名解析到 <IP>
- 已知风险与建议：<资源余量、单点、证书续期、监控缺失>
- 部署记录：<记录文件路径>
```
