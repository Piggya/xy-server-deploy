# Host Profile Example

Copy this template to `local/references/host-profiles/<alias>.md` and fill in real values. Files under `local/` are excluded from git.

| Item | Value |
| --- | --- |
| SSH alias | `<alias>` |
| Public IP | `<SERVER_IP>` |
| User | `<SSH_USER>` |
| SSH port | `22` |
| Key | `keys/<alias>_ed25519` |
| OS | Alibaba Cloud Linux / RHEL family |
| Role | <short description> |

Never commit private keys, host inventories, or `.env` files.
