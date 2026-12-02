# devbox

容器化开发环境镜像，提供 Go / TypeScript / Python 三语言工具链与 SSH 接入，内置 [pi](https://github.com/earendil-works/pi) 编程智能体、pi-web 浏览器界面、pi-sync 多机配置同步、[herdr](https://herdr.dev/zh-cn/tui/docs/install/) 智能体终端工作区管理器、tmux 与 GitHub 官方 CLI（[gh](https://cli.github.com/)）。custom 镜像额外预装 [EasyTier](https://github.com/EasyTier/EasyTier) 组网工具、crane 与 tshark。提供 Linux 与 macOS 两套构建：Linux 版缓存跟随 `/root` bind 持久化到宿主机；macOS 版缓存放在容器内 `/cache`，避开 macOS 文件共享的性能开销。

## 文件说明

| 文件 | 用途 |
| --- | --- |
| `install-host.sh` | 在 Debian 13 / Ubuntu 24.04 宿主机直接安装基础工具与 custom 扩展, 支持 amd64/arm64, 不依赖 Docker |
| `linux.dockerfile` | Linux 版镜像构建，基于 Debian 13 slim，缓存放 `/root` 跟随 bind 持久化 |
| `linux.entrypoint.sh` | Linux 版入口脚本，启动时恢复 `/root` 默认文件、把容器环境变量桥接到 SSH 登录 shell、注入 Git/SSH 配置并启动 sshd |
| `mac.dockerfile` | macOS 版镜像构建，与 Linux 版内容一致，差异是缓存目录统一指向容器内 `/cache` |
| `mac.entrypoint.sh` | macOS 版入口脚本，在 Linux 版基础上多桥接四个缓存目录环境变量 |
| `docker-compose.local.yml` | 本地构建运行，直接使用仓库里的 `linux.dockerfile` |
| `docker-compose.ghcr.yml` | 直接运行 GitHub Action 构建推送的 GHCR 镜像，无需本地构建 |
| `docker-compose.custom.yml` | 以 GHCR 镜像为基础叠加本地自定义扩展运行，适合多机共用同一基础镜像再做少量差异化 |
| `custom.dockerfile` | 自定义扩展的构建文件，`FROM` GHCR 镜像后安装 EasyTier、crane 与 tshark，并替换 devbox 管理脚本与入口脚本 |
| `custom.entrypoint.sh` | 自定义入口脚本，执行机器特有逻辑和可选的 EasyTier 自动启动，再委托原镜像的入口脚本 |
| `internal-scripts/devbox.sh` | 容器和 root 宿主机共用的 `devbox` 命令, 提供 pi-web 与 easytier 手动启停、pi 进程一键清理, 不依赖 systemd |
| `.github/workflows/build-push.yaml` | GitHub Action，手动触发，按 mac/linux 两种变体各自构建 amd64/arm64 并推送 `ghcr.io/xyzensun/devbox-{mac,linux}`，tag 为 `latest` 与 7 位 commit sha |

## 使用

三种运行方式任选其一，均在仓库根目录执行：

```bash
# 本地构建
docker compose -f docker-compose.local.yml up -d --build

# 使用 GHCR 预构建镜像
docker compose -f docker-compose.ghcr.yml up -d

# 基础镜像 + 本地自定义扩展
docker compose -f docker-compose.custom.yml up -d --build
```

启动后 `ssh root@localhost -p 22222` 进入容器，浏览器访问 `http://localhost:10001` 使用 pi-web（默认密码 `devbox-pi-web`）。`/root` 持久化在 `./data/root`，代码目录为 `./workspace`。

Linux 与 macOS 基础镜像都预装 herdr 和 tmux。通过 SSH 进入容器后执行 `herdr` 或 `tmux` 使用，均不自动启动。herdr 使用官方安装器安装稳定通道最新版，安装到 `/usr/local/bin/herdr`，避免 `/root` 挂载覆盖。

两个基础镜像都预装 GitHub CLI（`gh`），走 GitHub 官方 apt 源 `https://cli.github.com/packages`，版本跟随上游稳定版（比 Debian 13 自带的 2.46 新），安装包自带 bash 补全。`gh auth login` 的凭据存在 `/root/.config/gh`，Linux 版跟随 `./data/root` 持久化，容器重建后不用重新登录；mac 版 `/root` 在容器内，容器删除后需要重新登录。

容器内使用 `devbox` 命令管理服务：`devbox pi-web start` 后台启动 pi-web（日志在 `/root/.pi-web.log`），`devbox pi-web stop` 停止，`devbox pi-kill` 一键清理所有 pi 进程。

仅 custom 镜像预装 EasyTier 组网工具（`easytier-core` 与 `easytier-cli`，默认版本 `2.6.4`），使用 `docker-compose.custom.yml` 运行，但不预置配置也不默认随容器启动。自行编写 `/root/easytier/config/config.toml` 后执行 `devbox easytier start` 拉起，`devbox easytier status` 查看虚拟 IP、监听地址与对等节点，日志在 `/root/easytier/logs/easytier.log`（error 级，EasyTier 原生轮转：单文件 10MiB、当前文件加 2 份备份共 3 份，运行期间自动轮转，控制台输出已关闭）。配置放在 `/root` 下跟随 bind 持久化，容器重建不会丢失。custom Compose 中的 `10010/tcp` 与 `10010/udp` 已映射到宿主机，对应配置文件里的 `listeners`，其他节点可直连入站；当前镜像不装 TUN 相关依赖，使用 TUN 模式需自行在 compose 里追加 `/dev/net/tun` 与 `NET_ADMIN`。

custom 镜像仍基于 GHCR 的 `devbox-linux:latest`。更新这些基础工具时，先构建并发布新版基础镜像，再执行 `docker compose -f docker-compose.custom.yml build --pull` 和 `docker compose -f docker-compose.custom.yml up -d`，确保 custom 使用新版基础镜像。

## Linux 宿主机直接安装

已有独立 Linux 虚拟机或开发机时, 可以直接安装到宿主机. 脚本支持 Debian 13 / Ubuntu 24.04 的 amd64 和 arm64, 工具和个人配置按 root 用户安装. 普通用户通过 `sudo -H` 运行, 已登录 root 时直接执行 `bash install-host.sh`. 需要克隆完整仓库, 脚本会复用 `internal-scripts/devbox.sh`, 不支持只下载一个脚本运行.

```bash
git clone git@github.com:XyzenSun/devbox.git
cd devbox
sudo -H bash install-host.sh

# 只安装基础镜像对应的工具, 跳过 EasyTier / crane / tshark
sudo -H bash install-host.sh --base-only
```

默认安装 Go 最新稳定版及 gopls、dlv、staticcheck, Node.js 24、TypeScript、ts-node, Python 3、pip、venv, Git、gh、lazygit、tmux、herdr、fd、ripgrep, pi、pi-web 与 pi-sync, 以及 custom 镜像里的 EasyTier、crane、tshark. gh 使用 GitHub 官方 apt 源, Node.js 使用 NodeSource 24.x 源, herdr 使用官方安装器. Go、lazygit、crane 下载后校验上游 SHA256; EasyTier 与镜像一样默认使用 `2.6.4`, 可通过 `sudo -H env EASYTIER_VERSION=2.6.4 bash install-host.sh` 指定版本.

工具安装到系统目录和 `/root/go/bin`, Go 使用 `/usr/local/go`, npm 全局工具固定装到 `/usr/local` (不依赖 root 已有的 npm prefix). root 的 GOPATH 为 `/root/go`, GOPROXY、npm registry 和 pip index 与镜像使用相同镜像源. 脚本安装或更新这些工具及对应 apt 源, 可能替换已有的 `/usr/local/go` 和系统 Node.js, 适合专用开发机. 如果已有发行版的 `libnode-dev`, 脚本会在修改系统前退出, 需要先确认依赖并手动移除该包, 避免与 NodeSource 的开发头文件冲突. 可以重复执行以重试失败步骤或更新工具; 已有的 lazygit 配置、pi 个人设置和 pi-web 密码会保留, Bash 初始化段也只添加一次. 不执行系统升级、`apt autoremove` 或缓存清理.

宿主机沿用已有 SSH 服务, 不安装 sshd, 不调整 SSH 端口、root 登录权限、密码、公私钥或 Git 签名配置, 不覆盖 `/etc/environment`. Python 保留系统的 PEP 668 限制, 项目需要安装 Python 依赖时使用 `python3 -m venv .venv`. 这与容器内允许 pip 直接修改系统环境的做法有区别.

安装完成后进入 root 登录 shell, 直接使用 `pi`、`herdr` 或 `tmux`. pi-web 与 EasyTier 均不自动启动, 也不注册开机启动. pi-web 首次安装时生成随机密码, 保存在仅 root 可读的 `/etc/devbox/host.env`, 默认监听 `0.0.0.0:10001`. 修改密码、端口或 `PI_WEB_ALLOWED_HOSTS` 后重启服务即可, `devbox` 每次执行会读取此文件. 登录环境通过 `/etc/profile.d/devbox.sh` 加载, 不需要手动导出密码.

```bash
sudo -i
# 查看或修改密码和监听配置
nano /etc/devbox/host.env
devbox pi-web start
devbox pi-web status
# pi-web 日志: /root/.pi-web.log

# EasyTier 配置自行编写, 安装器不会预置组网信息
mkdir -p /root/easytier/config
nano /root/easytier/config/config.toml
devbox easytier start
devbox easytier status
```

服务采用与容器相同的 nohup 手动启停方式, 重启机器后需要重新启动. 宿主机没有 Compose 端口映射, pi-web 和 EasyTier 使用它们实际监听的端口, 按需调整已有防火墙. `devbox pi-kill` 会结束本机所有匹配的 pi 进程, 使用前确认没有需要保留的会话.

## 运行时环境变量

在 compose 文件的 `environment` 段直接填写，无需 .env 文件。所有变量均可省略，省略时仅跳过对应配置。

| 变量 | 用途 |
| --- | --- |
| `PI_WEB_PASSWORD` | pi-web 登录密码，默认 `devbox-pi-web` |
| `PI_WEB_PORT` | pi-web 监听端口，默认 `10001`，需与 compose `ports` 的容器侧映射保持一致 |
| `PI_WEB_ALLOWED_HOSTS` | 额外信任的 Host 名，逗号分隔、精确匹配。通过域名或反向代理暴露到公网时必须声明，否则 Next.js 校验 Host 头失败会拒绝请求（Untrusted request），例如用 `https://devbox.example.com` 访问时填 `devbox.example.com` |
| `PI_WEB_AUTO_RUN` | 设为 `true`/`1`/`yes`/`on` 时，容器启动即自动运行 pi-web（内部执行 `devbox pi-web restart`，幂等），默认不自动 |
| `EASYTIER_AUTO_RUN` | 仅 custom 镜像支持。设为 `true`/`1`/`yes`/`on` 时，容器启动即自动运行 easytier（内部执行 `devbox easytier restart`，幂等），默认不自动。需先自行编写 `/root/easytier/config/config.toml`，未编写时仅告警不阻断启动 |
| `GIT_USER_NAME` / `GIT_USER_EMAIL` | 启动时写入容器内 Git 全局配置 |
| `SSH_PRIVATE_KEY` | 写入 `/root/.ssh/id_ed25519` 的私钥内容（容器出站 SSH，git 走 `~/.ssh` 自动使用）；未填 `SSH_PUBLIC_KEY` 时自动从它导出公钥 |
| `SSH_PUBLIC_KEY` | 写入 `/root/.ssh/authorized_keys` 与 `/root/.ssh/id_ed25519.pub`；留空则由 `SSH_PRIVATE_KEY` 自动派生，无需手填以免粘贴出错 |
| `ROOT_PASSWORD` | root 密码，设置后才开启 SSH 密码登录，否则仅密钥登录 |
| `SSH_PORT` | 容器内 sshd 监听端口，默认 22222 |
