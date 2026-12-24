# Server Deploy

SSH-based toolkit for deploying, upgrading, migrating and troubleshooting Docker Compose services on Linux servers (Alibaba Cloud Linux / RHEL family).

## Features

- Read-only environment probing and preflight checks
- Docker Compose deployment with confirmation gates
- Backup and rollback procedures
- Security baseline and key-management guidance
- Reusable templates and recipes

## Usage

See `SKILL.md` and `references/` for command sequences, safety gates, host profiles and recipes.

## Safety

Private keys, host inventories and `.env` files are user data and are excluded from this repository. Never commit credentials.
