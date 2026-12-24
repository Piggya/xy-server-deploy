# compose 模板使用说明

1. 复制整个目录到目标机：`/opt/<service>/`。
2. 把 `.env.example` 复制为 `.env`，生成真实密码（`openssl rand -base64 24`），然后 `chmod 600 .env`。
3. 修改 `docker-compose.yml`：
   - `APP_IMAGE` 固定版本 tag，不使用 `:latest`
   - `APP_PORT` 与应用实际监听端口一致
   - 健康检查路径按应用真实接口修改；镜像里没有 `wget`/`curl` 时换成应用自带命令
   - 需要公网入口时，`nginx.ports` 改为 `"80:80"` 与 `"443:443"`，并挂载证书
4. 确认宿主机目录：`data/`、`conf/nginx/`、`conf/certs/`。
5. 先运行 `preflight.sh`，再运行 `deploy.sh --apply`。

注意：
- `nginx` 的 `cap_add` 是官方镜像以 root 主进程启动所需的最小集合；若改用非 root 镜像，按镜像说明调整。
- 模板里的 `mem_limit`/`cpus` 是保守值，按服务实际占用调整。
- 绑定挂载在 SELinux Enforcing 下需要加 `:z` 或 `:Z`。
- `.env` 含明文密码，备份目录权限 700，文件 600。
