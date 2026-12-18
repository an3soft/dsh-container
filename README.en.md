English | [Русский](README.md)

# dsh-container

`dsh-container` packages the npm release of [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) as a ready-to-run Docker service for `linux/amd64` and `linux/arm64`.

- **Ready to run:** DSH and its runtime dependencies are preinstalled; no Node.js or npm setup is required on the host.
- **LAN access:** Access the Web UI from multiple devices, including over plain HTTP and from headless hosts.
- **Optional key authentication:** One shared administrator key can protect every page, static asset, API, and WebSocket outside the login endpoint.
- **Hardened and persistent:** Runs as non-root; the recommended deployment uses a read-only root filesystem, drops Linux capabilities, and stores configuration and workspace data separately.
- **Web management:** View effective container settings and request a graceful restart from the Web UI.
- **.NET 10:** The .NET 10 SDK and runtime are installed in the container.

![DSH Container settings](docs/settings.png)

![DSH Container administrator sign-in](docs/login.en.png)

> [!WARNING]
> **Do not expose this service directly to the public internet.** Set `DSH_CONTAINER_KEY` for LAN, reverse-proxy, or any non-local access; without it, any client that can reach the published port is admitted as the owner. The shared key is intended only for a trusted LAN or a single-administrator deployment behind external HTTPS and access policy. It does not replace TLS, multi-user authorization, or public access controls, and trusted-host is not authentication.

## Quick start

All commands below run in a Linux or WSL 2 (Ubuntu) terminal, not in PowerShell/CMD. The examples assume the project lives in `~/dsh-container` and data lives in `~/dsh`.

### Docker Compose

```bash
cd ~/dsh-container
mkdir -p ~/dsh/workspace ~/dsh/dsh-home
[ -f ~/dsh/.env ] || cp .env.example ~/dsh/.env
chmod 600 ~/dsh/.env
sudo chown -R 1000:1000 ~/dsh
docker compose --env-file ~/dsh/.env build --no-cache
docker compose --env-file ~/dsh/.env up -d
```

`docker compose` builds and starts the container from the current repository; local access only is allowed by default. You can edit `~/dsh/.env` before starting. Open <http://localhost:3080> after the health check passes. The directories `~/dsh/workspace` and `~/dsh/dsh-home` are mounted at `/home/node` and `/home/node/.dsh` and survive container recreation and updates.

### Docker

Prepare `~/dsh` and `~/dsh/.env` as shown above (if you have not done so yet) and build the image:

```bash
cd ~/dsh-container
docker build --no-cache -t dsh-container:latest .
```

```bash
docker run -d \
  --name dsh-container \
  --restart unless-stopped \
  --init \
  --read-only \
  --cap-drop ALL \
  --security-opt no-new-privileges:true \
  --stop-timeout 20 \
  -p 127.0.0.1:3080:3080 \
  --env-file ~/dsh/.env \
  --tmpfs /tmp:rw,exec,nosuid,nodev,size=512m,mode=1777 \
  --mount type=bind,src="$HOME/dsh/workspace",dst=/home/node \
  --mount type=bind,src="$HOME/dsh/dsh-home",dst=/home/node/.dsh \
  dsh-container:latest
```

Open <http://localhost:3080> after the health check passes. Data lives in `~/dsh/workspace` (workspace) and `~/dsh/dsh-home` (DSH settings) and remains after the container is removed; delete those directories manually to remove the data.

For LAN or reverse-proxy access, expose the port on the required interface (`-p 0.0.0.0:3080:3080` for Docker or `DSH_CONTAINER_BIND_ADDRESS=0.0.0.0` in `~/dsh/.env` for Docker Compose), list the actual host names/IPs in `DSH_CONTAINER_TRUSTED_HOSTS`, and add `-e "DSH_CONTAINER_KEY=your-private-key"` (or set it in `~/dsh/.env`) to enable single-administrator authentication first. See the [guide](docs/guide.en.md) for key validation, cookie behavior, the advertised public URL, and reverse-proxy requirements.

## Windows: run in WSL 2

On Windows, run the container inside **WSL 2** with Docker Desktop and WSL integration enabled:

1. Install Docker Desktop. In **Settings → General**, make sure **WSL 2** is used; if a Virtual Machine Manager choice is available, do not select Docker VMM — it does not support bind-mounting paths from WSL distributions.
2. In **Settings → Resources → WSL Integration**, enable integration for the required distribution (for example, Ubuntu) and click **Apply & restart**.
3. In an Ubuntu terminal, verify that the commands are available:
   ```bash
   docker version
   docker compose version
   ```
4. Clone the repository and run the quick-start commands from the Ubuntu terminal. Keep the project (`~/dsh-container`) and data (`~/dsh`) in the Linux filesystem, not on `C:` or under `/mnt/c`.

The WSL 2 Linux filesystem (ext4) provides native I/O speed, correct UID/GID 1000 ownership and permissions, symlinks, and file-change events (inotify). Bind-mounting directories from Windows drives (`-v "C:\DSH\workspace:/home/node"`) and working under `/mnt/c` go through the slow 9p layer and often break permissions, file watchers, and performance — especially noticeable in a DSH workspace where the agent actively reads and modifies many files. Do not use Windows paths as bind-mount sources. The `sudo chown -R 1000:1000 ~/dsh` command is needed because the container runs as UID/GID 1000 and ext4 preserves file ownership.

### Workspace access

Inside the container the workspace is `/home/node`, backed by `~/dsh/workspace` in Ubuntu; DSH settings live in `~/dsh/dsh-home` (container path `/home/node/.dsh`).

- From a Windows browser, the Web UI is available at <http://localhost:3080>: Docker Desktop forwards the port published in WSL to Windows localhost.
- From Windows Explorer, open `\\wsl$\Ubuntu\home\<user>\dsh\workspace` (or `\\wsl.localhost\Ubuntu\...`). Check the distribution name with `wsl -l -v` and the user name with `whoami` in Ubuntu.
- To edit files from Windows, use VS Code with the WSL extension (`code ~/dsh/workspace` from the Ubuntu terminal). `\\wsl$` is convenient for occasional access, but working with files through it is slower than native access in WSL.
- Back up data and settings from WSL (for example, archive `~/dsh`), not by copying through `C:`.

See [Docker Desktop WSL 2 backend](https://docs.docker.com/desktop/features/wsl/) and [Working across Windows and Linux file systems](https://learn.microsoft.com/windows/wsl/filesystems).

## Documentation

The [complete guide](docs/guide.en.md) covers persistent deployment, LAN access, configuration, Web UI management, security, and updates.

## License

[MIT](LICENSE)
