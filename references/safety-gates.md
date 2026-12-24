# 危险操作门禁

门禁的目的不是拖慢部署，而是避免"一条命令让服务器失联或数据蒸发"。分级按**不可逆程度**和**影响半径**，不按命令长短。

## 分级表

### 绿色：只读，直接执行

```bash
ls -la /opt
cat /etc/os-release
df -hT; free -m; ss -tulpn
docker ps -a; docker logs --tail=100 <c>; docker inspect <c>
docker compose config
systemctl status docker; journalctl -u docker --since '1 hour ago'
curl -I http://127.0.0.1:8080/
dnf info nginx; dnf list installed | grep docker
sha256sum <file>
```

判断标准：不写文件、不改服务、不改网络、不调外部写接口。

### 黄色：可执行，执行后汇报

```bash
sudo dnf install -y <pkg>
mkdir -p /opt/<service>/{data,conf,backup}
docker pull nginx:1.27-alpine
docker compose up -d
openssl rand -base64 24    # 生成密码，不回显给第三方
firewall-cmd --list-services
```

判断标准：新增资源、启动容器、可回滚；不影响既有业务；失败不会丢数据。执行后一句话汇报结果。

### 红色：先确认，四项齐全才执行

| 类别 | 示例 |
|---|---|
| 删除/覆盖 | `rm`、`mv` 覆盖、`> 配置文件`、`docker compose down -v`、`docker volume rm`、`docker system prune -a --volumes`、删除备份 |
| 安全配置 | `sshd_config`、firewalld/ufw/iptables、SELinux、sudoers、`authorized_keys`、云安全组 |
| 生命周期 | `reboot`、`shutdown`、`systemctl stop/restart` 关键服务、`dnf upgrade`、内核/驱动升级 |
| 数据 | 数据库 `DROP`/`RESTORE`/覆盖导入、`mkfs`/分区/挂载、递归 `chmod`/`chown`、迁移数据目录 |
| 权限升级 | `privileged: true`、挂载 `docker.sock`、`network_mode: host`、`--cap-add SYS_ADMIN` |
| 外部代码 | `curl ... | bash`、来源不明的二进制、非官方仓库脚本 |
| 凭据 | 重置密码、轮换密钥、修改 `authorized_keys` |

## 确认话术（固定格式）

```
将执行：<完整命令，含路径和参数>
影响：<会改变/删除什么；哪些容器、站点、用户会受影响>
回滚：<备份位置 + 恢复命令；无回滚手段要明说>
影响范围：<主机 / 数据 / 公网可见性 / 停机时长>
```

必须等待用户明确回复"确认/继续/可以/执行"。以下不算确认：
- "你看着办"
- "应该没事"
- 只回复了一个表情
- 之前对同类操作的授权（每次授权只对当次有效）

用户拒绝或犹豫时，给出更安全的替代方案（见下文）。

## 破坏性操作的前置动作

1. **先看后删**：`ls -la <path>`，确认路径和内容；禁止 `rm -rf $VAR`、禁止未加引号的通配符。
2. **优先移走而非删除**：`mv <path> <path>.bak.$(date +%F-%H%M)`，观察一段时间再清理。
3. **先备份**：`scripts/backup.sh` 或 `cp -a`，验证备份可读（`tar tzf` / `sha256sum -c`）。
4. **先演练**：`deploy.sh` 默认只打印计划；数据库变更先在临时库执行。
5. **限制半径**：只操作目标目录/容器，不写 `/`、`/etc`、`/var` 级别通配。
6. **可回滚**：记录命令、旧文件、旧镜像 tag、旧配置。

## 常见危险操作的替代方案

| 危险做法 | 更安全的做法 |
|---|---|
| `docker compose down -v` | 先 `docker compose down`（保留卷），确认无需数据后再讨论删卷 |
| `docker system prune -a --volumes` | `docker system df` 看占用 → `docker image prune`（仅悬空）→ 确认后逐项清理 |
| 直接改 `sshd_config` | drop-in 文件 + `sshd -t` + 保留旧会话 + 新会话验证 |
| `setenforce 0` | 保持 Enforcing，绑定挂载加 `:z`，按 AVC 日志加策略 |
| `chmod -R 777` | `chown -R <user>:<group>` + `chmod 750/640` |
| 数据库端口开公网 | 绑定 `127.0.0.1` + SSH 隧道 |
| 面板默认密码直接上线 | 立即设强密码 + 只监听本机 + 反代加 Basic Auth |
| `curl ... | bash` | 下载脚本 → 阅读关键部分 → 校验来源 → 再执行 |
| `:latest` 自动更新 | 固定 tag，升级前备份，保留上一版 tag |
| 直接在生产库 `RESTORE` | 先恢复到临时库验证，再切换 |

## 防锁死检查（SSH / 防火墙）

任何可能切断连接的变更前：

1. 当前会话保持不退出。
2. 有第二条进入路径（控制台 VNC、另一台跳板机、云助手）。
3. `sshd -t` / `firewall-cmd --check-config` 先校验。
4. 变更后立即用新会话验证，再关闭旧会话。
5. 有回滚文件（`.bak.<date>`）和回滚命令。
6. 确认云安全组不会同时改动 22 端口。

## 失败处理规则

- 同一命令连续失败 **3 次**即停止，不换着花样重试。
- 不通过"降低安全等级"绕过问题（关 SELinux、关防火墙、`--privileged`、`--no-verify` 类做法）。
- 不删除现场（容器、日志、备份）来"清理干净"。
- 生产故障优先回滚到上一可用版本，保留日志后再分析。
- 失败后汇报：已执行命令、原始错误、已排查项、下一步建议、需要用户决定的事项。

## 记录要求

红色操作执行后，在部署记录中追加：

```
[时间] 操作：<命令>
原因：<为什么必须做>
影响：<受影响对象>
回滚：<如何撤销>
结果：<成功/失败 + 关键输出>
```

记录位置：`~/.deploy-records/<service>-<date>.log` 或用户指定目录。记录里不得出现明文密码。
