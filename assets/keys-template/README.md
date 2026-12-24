# 服务器 SSH 密钥（用户数据区）

本目录由使用者维护，存放已授权服务器的登录私钥。Skill 的打包、升级、覆盖安装都不会写入、上传或删除这里的内容。

## 目录约定

- 私钥文件名：`<别名>_ed25519`，每台主机一把，不复用
- `hosts.conf`：主机登记表，供 Agent 自动匹配别名与密钥
- `*.pub`：公钥，可留可删
- 权限：目录 `700`，私钥 `600`，`hosts.conf` `600`
- 禁止：提交 git、贴入聊天或日志、复制进容器、放进 Web 根目录

## hosts.conf 格式

```text
# alias|host|port|user|key_file|note
panel-server|203.0.113.10|22|root|panel-server_ed25519|示例，替换为真实主机
```

## 接入新主机

在 Skill 根目录执行：

```bash
bash scripts/setup-key.sh --alias <别名> --host <IP或域名> --user <登录用户> \
  --key <别名>_ed25519 --import /path/to/id_ed25519 \
  --write-ssh-config --test
```

脚本会校验私钥格式、设置 `600`、导出公钥与指纹、写入 `hosts.conf`；只有加 `--write-ssh-config` 才会改 `~/.ssh/config`（先备份）。私钥内容不会回显。

## AI 使用要求

使用本 Skill 的 AI 只读取密钥**路径**与公钥指纹，不读取、不复制、不保存私钥内容；私钥只由 `ssh` 进程读取。禁止把密钥写入记忆、日志、任务、报告或聊天。完整约束见 `references/key-management.md` 第 5 节。

## 风险提示

- 本目录位于 Skill 内，任何「整目录拷贝、同步、备份」都会带走私钥；不要把 Skill 放在公开网盘同步目录。
- 升级或重装 Skill 前先备份本目录；卸载 Skill 时注意保留。
- 密钥丢失且密码登录已关闭时，只能从云控制台 Workbench/VNC 通道进入修复。
