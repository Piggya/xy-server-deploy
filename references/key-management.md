# 密钥管理

本 Skill 把 SSH 私钥统一放在 Skill 根目录的 `keys/`，作为**使用者数据区**。Agent 只读取路径、指纹和主机登记，不读取私钥内容。

## 1. 目录契约

```text
server-deploy/
├── keys/                     # 使用者数据，Agent 可读路径、不可外传
│   ├── README.md             # 本目录说明（可由模板生成）
│   ├── hosts.conf            # 别名|主机|端口|用户|密钥文件|备注
│   ├── <alias>_ed25519       # 私钥 600
│   └── <alias>_ed25519.pub   # 公钥（自动导出）
├── scripts/setup-key.sh      # 导入、登记、写别名、连接测试
├── scripts/package-skill.py  # 打包，自动排除 keys/
└── scripts/check-no-secrets.sh
```

规则：

| 项 | 约定 |
|---|---|
| 归属 | `keys/` 由使用者维护；安装后由用户或 Agent 放入密钥 |
| 打包 | `package-skill.py` 永不包含 `keys/`；`check-no-secrets.sh --dist` 会拦截误打包 |
| 升级 | 分发包不含 `keys/`，解压覆盖不会删除或覆盖现有密钥；**不要删除整个 Skill 目录再安装** |
| git | 已在 `.gitignore` 排除；禁止 `git add -f keys/` |
| 权限 | 目录 700、私钥 600、`hosts.conf` 600（Windows 用 `icacls` 限制到当前用户） |
| 内容 | 不 `cat`、不回显、不复制进日志/聊天/命令行/容器/Web 目录 |

风险：密钥在 Skill 内，任何「整目录同步/备份/发群」都会带走私钥。不要把 Skill 放在公开网盘同步目录；交付他人前用 `package-skill.py` 生成 zip，而不是压缩整个目录。

## 2. 主机登记

`keys/hosts.conf` 是机器可读的登记表，Agent 接单时先查这里：

```text
# alias|host|port|user|key_file|note
panel-server|203.0.113.10|22|root|panel-server_ed25519|阿里云 Linux 3 / 宝塔面板
```

```bash
# 列出已登记主机（不含密钥内容）
bash scripts/setup-key.sh --list

# 查某别名
awk -F'|' '$1=="panel-server"{print $2, $3, $4, $5}' keys/hosts.conf
```

字段顺序固定；`key_file` 只能是 `keys/` 下的文件名，不含路径。新增、修改一律走 `setup-key.sh`，不要手写后忘记权限。

## 3. 首次接入

用户提供私钥文件（路径、下载目录或粘贴到本机均可），在 Skill 根目录执行：

```bash
bash scripts/setup-key.sh \
  --alias panel-server \
  --host 203.0.113.10 \
  --user root \
  --key panel-server_ed25519 \
  --import /path/to/id_ed25519 \
  --write-ssh-config \
  --test
```

脚本依次完成：

1. 建 `keys/`（700），缺 README 时从 `assets/keys-template/` 生成
2. 复制私钥到 `keys/<key_file>`，`chmod 600`
3. 校验是 OpenSSH/PEM 私钥；导出 `.pub` 和 SHA256 指纹
4. 登记 `hosts.conf`（别名冲突且参数不同时报错，需 `--force`）
5. `--write-ssh-config` 时备份 `~/.ssh/config` 并追加 `Host` 块（Git Bash 下自动转成 `C:/...` 路径）
6. `--test` 时用 `BatchMode` 连接 10 秒超时，失败返回码 3

如果密钥已在 `keys/`，省略 `--import` 即可。只想登记、不改本机配置时不要加 `--write-ssh-config`。

### 首次连接核对指纹

`--test` 使用 `StrictHostKeyChecking=accept-new`（首次自动信任）。正式环境应让用户从云控制台或既有会话核对主机指纹：

```bash
ssh-keygen -lf keys/<key>.pub                       # 本机密钥指纹
ssh <alias> 'ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub'   # 服务器主机指纹（需先能登录）
```

对不上就停止，不要继续部署。

## 4. 密钥类型与口令

| 情况 | 处理 |
|---|---|
| ed25519 无口令 | 推荐；Agent 可非交互使用 |
| RSA 2048+ 无口令 | 可用；优先 ed25519 |
| 带口令 | Agent 无法在 `BatchMode` 下使用。请用户提供无口令专用密钥，或由用户手动建立会话 |
| `.ppk`（PuTTY） | 先 `puttygen key.ppk -O private-openssh -o id_ed25519` 转换 |
| 只有 `.pub` | 无法登录，向用户说明需要私钥 |
| 私钥权限过宽 | OpenSSH 直接拒绝；`chmod 600 keys/<key>` |

不要为图省事生成无口令 root 密钥并长期复用；每台主机独立密钥，便于单台吊销。

## 5. AI 强制约束：只读、不保存

适用于所有使用本 Skill 的 AI：主 Agent、子 Agent、自动化流程。违反任一条即停止操作并告知用户。

- **"只读"**：私钥只由 `ssh` 进程读取，Agent 不读取、不展示、不复制内容。
- **"不保存"**：除 `keys/` 中原有文件外，不在任何位置产生副本。

### 5.1 允许

- 读取 `keys/hosts.conf`、`keys/README.md`、`ls -l` 查看权限
- 运行 `scripts/setup-key.sh`（脚本内部做格式校验，不回显内容）
- `ssh -i keys/<key>` 或 `ssh <alias>`
- 展示公钥与 SHA256 指纹
- 用户明确要求时，备份到用户指定路径

### 5.2 禁止

- 用 `cat`/`head`/`tail`/`grep`/`xxd`/`base64`/编辑器/文件读取工具打开私钥
- 复制、移动、改名、删除私钥；在 `keys/` 外生成副本（`/tmp`、`~/.ssh`、项目目录、桌面）
- 写入记忆、任务、日志、部署记录、报告、Issue/PR、聊天消息
- 作为命令参数、环境变量、heredoc、Docker secret 传递内容
- 上传到模型、服务、网盘；加入检索索引或向量库
- 对 `keys/` 执行 `tar`、`zip`、`scp`、`rsync`、`git add`

### 5.3 操作细节

- 涉及 `keys/` 的命令禁用 `set -x` / `bash -x`，避免内容进入调试输出
- 命令行只出现路径；不要把私钥内容放进 shell 变量
- 子 Agent 只传路径与别名，不传内容
- 用户粘贴私钥：不重复、不回显、不写入任何文件；提示改用文件路径，并建议轮换
- 出错时只报告路径、错误码和 `ssh` 输出；不要为"排查"打开密钥
- 报告只写「密钥位于 keys/<文件名>」和公钥指纹
- 升级/备份：`keys/` 只由用户备份；Agent 不生成隐式副本
- 怀疑内容已进入日志/仓库/聊天：立即停止，建议轮换密钥并检查 `authorized_keys`

### 5.4 自检

执行涉及密钥的操作前逐条确认：

1. 我是否要打开文件内容？是 → 停止，改用路径
2. 我是否要复制到别处？是 → 停止，除非用户明确要求并指定位置
3. 内容是否会进入上下文、日志、命令输出？会 → 改命令
4. 子 Agent 拿到的是否只有路径？
5. 我是否能只用 `setup-key.sh` 和 `ssh` 完成？

### 5.5 审计

- `bash scripts/check-no-secrets.sh`：检查 `keys/` 外是否出现私钥副本或 `.env`
- `bash scripts/setup-key.sh --list`：只输出元数据
- 交付报告与部署记录只含路径、别名、指纹

## 6. 轮换与吊销

1. 在 `keys/` 内生成新密钥（不要放 `/tmp`）：`umask 077; ssh-keygen -t ed25519 -f keys/<alias>_ed25519_new -N ''`
2. 用临时别名登记并验证：`setup-key.sh --alias <alias>-new --host <IP> --user <user> --key <alias>_ed25519_new --test`
3. 把新公钥追加到服务器（红色操作，先确认）：`ssh-copy-id -i keys/<alias>_ed25519_new.pub <user>@<IP>`
4. 用新密钥登录成功后再移除旧公钥，并切换主别名：
   `setup-key.sh --alias <alias> --host <IP> --user <user> --key <alias>_ed25519_new --write-ssh-config --force --test`
5. 用户确认后删除旧私钥与 `.pub`，更新 `hosts.conf` 与 `~/.ssh/config`
6. 全程保留一个已登录会话，避免锁死

## 7. 密钥丢失

- 密码登录已关闭时，从云厂商控制台 Workbench / VNC 进入，修复 `authorized_keys` 或临时恢复密码登录后再关闭
- 不要在无法登录时反复改 sshd 配置或重启 sshd
- 恢复后按 `references/security-baseline.md` 的防锁死流程重新加固

## 8. 分发与升级

```bash
# 本地自检（允许 keys/ 内私钥）
bash scripts/check-no-secrets.sh

# 生成分发包（自动排除 keys/、host-profiles/、dist/，并扫描私钥）
python3 scripts/package-skill.py

# 对已解压的目录做严格检查（可选）
bash scripts/check-no-secrets.sh --dist dist/unpacked/server-deploy
```

升级步骤：

1. 由用户备份（或用户指定位置）：`cp -a keys ~/keys-backup-$(date +%F)`；Agent 不擅自复制
2. 解压新包**覆盖**到原 Skill 目录；不要先 `rm -rf` 整个目录
3. 确认 `keys/hosts.conf` 与私钥仍在
4. `bash scripts/setup-key.sh --list` 验证登记未丢

## 9. 常见故障

| 现象 | 原因 | 处理 |
|---|---|---|
| `Permission denied (publickey)` | 公钥未写入服务器、密钥不匹配、权限过宽 | 核对指纹与 `authorized_keys`，`chmod 600` |
| `Load key ... invalid format` | PPK 或损坏 | 用 `puttygen`/`ssh-keygen` 转换 |
| 连接卡住后超时 | 安全组未放行、sshd 未监听、IP 错误 | 查安全组、`ss -ltnp | grep :22` |
| `Host key verification failed` | 主机重装或换了 IP | 核对新指纹后 `ssh-keygen -R <host>` |
| 升级后密钥消失 | 删除了整个 Skill 目录再安装 | 从备份恢复；以后按第 8 节升级 |
| 脚本提示别名已存在 | 旧 `~/.ssh/config` 有同别名 | 手工合并，或换别名 |
