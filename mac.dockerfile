# 容器化开发环境 - Go TS Python(不用Venv) - macOS 版
# 缓存放/cache 走容器内文件系统 避开 macOS 文件共享开销

# Debian13 slim 基础镜像
FROM debian:13-slim

# 运行时环境变量

ENV LANG=C.UTF-8 \
    LANGUAGE=C.UTF-8

# 更新APT 安装系统基础工具 

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates  curl git nano openssh-client openssh-server tmux unzip zip vim wget \
    && apt-get autoremove -y \
    && apt-get clean

# 从官方最新 release 安装 lazygit, 校验下载文件后再解包
RUN set -eux; \
    release_dir="$(mktemp -d)"; \
    curl -fsSL -o "$release_dir/release.json" https://api.github.com/repos/jesseduffield/lazygit/releases/latest; \
    version="$(grep -m1 -oE '"tag_name"[[:space:]]*:[[:space:]]*"v[0-9]+\.[0-9]+\.[0-9]+"' "$release_dir/release.json" | cut -d '"' -f4 | cut -c2-)"; \
    test -n "$version"; \
    case "$(dpkg --print-architecture)" in \
        amd64) lazygit_arch=x86_64 ;; \
        arm64) lazygit_arch=arm64 ;; \
        *) echo '不支持的 lazygit 架构' >&2; exit 1 ;; \
    esac; \
    asset="lazygit_${version}_linux_${lazygit_arch}.tar.gz"; \
    release_url="https://github.com/jesseduffield/lazygit/releases/download/v${version}"; \
    curl -fsSL -o "$release_dir/$asset" "$release_url/$asset"; \
    curl -fsSL -o "$release_dir/checksums.txt" "$release_url/checksums.txt"; \
    checksum="$(awk -v asset="$asset" '$2 == asset { print }' "$release_dir/checksums.txt")"; \
    test -n "$checksum"; \
    (cd "$release_dir" && printf '%s\n' "$checksum" | sha256sum -c -); \
    tar -xzf "$release_dir/$asset" -C "$release_dir" lazygit; \
    install -m 0755 "$release_dir/lazygit" /usr/local/bin/lazygit; \
    rm -rf "$release_dir"; \
    lazygit --version

# GitHub CLI: 走 GitHub 官方 apt 源, 版本比 Debian 13 自带的 2.46 新且自带 bash 补全
# keyring 是已 dearmor 的 .gpg, 直接落盘即可, 无需安装 gnupg 再转换
RUN set -eux; \
    mkdir -p -m 755 /etc/apt/keyrings; \
    curl -fsSL -o /etc/apt/keyrings/githubcli-archive-keyring.gpg https://cli.github.com/packages/githubcli-archive-keyring.gpg; \
    chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg; \
    printf 'deb [arch=%s signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main\n' "$(dpkg --print-architecture)" > /etc/apt/sources.list.d/github-cli.list; \
    apt-get update; \
    apt-get install -y --no-install-recommends gh; \
    apt-get autoremove -y; \
    apt-get clean; \
    gh --version

# Git与SSH配置
RUN git config --system tag.gpgSign false \
    && git config --system commit.gpgsign false \
    && mkdir -p /run/sshd \
    && sed -i 's/^#*PermitRootLogin.*/PermitRootLogin yes/' /etc/ssh/sshd_config \
    && sed -i 's/^#*PasswordAuthentication.*/PasswordAuthentication yes/' /etc/ssh/sshd_config

# 安装语言环境 运行时

ENV PATH=$PATH:/usr/local/go/bin:/root/go/bin:/root/.local/bin \
    GOPATH=/root/go

# 缓存目录 统一放/cache 不挂载 走容器内原生文件系统 随容器删除一起回收
ENV GOMODCACHE=/cache/go-mod \
    GOCACHE=/cache/go-build \
    npm_config_cache=/cache/npm \
    PIP_CACHE_DIR=/cache/pip

# 配置Python 解除 system pip limit 配置pip镜像

ENV PIP_BREAK_SYSTEM_PACKAGES=1

RUN apt-get install -y --no-install-recommends  python3 python3-pip \
    && pip3 config set --global global.index-url https://mirrors.aliyun.com/pypi/simple/ \
    && apt-get autoremove -y \
    && apt-get clean

# GO 安装与配置国内镜像和工具链 自适应架构与最新稳定版

# 从官方 API 获取最新稳定版号, 避免手动维护版本
RUN go_version="$(curl -fsSL 'https://go.dev/dl/?mode=json' | grep -oE '"version": ?"go[0-9]+\.[0-9]+\.[0-9]+"' | head -1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+')" \
    && arch="$(dpkg --print-architecture)" \
    && wget -q https://go.dev/dl/go${go_version}.linux-${arch}.tar.gz \
    && tar -C /usr/local -xzf go${go_version}.linux-${arch}.tar.gz \
    && rm -f go${go_version}.linux-${arch}.tar.gz \
    && go env -w GOPROXY=https://goproxy.cn,direct \
    && go install -v golang.org/x/tools/gopls@latest \
    && go install -v github.com/go-delve/delve/cmd/dlv@latest \
    && go install -v honnef.co/go/tools/cmd/staticcheck@latest \
    && go clean -modcache \
    && go clean -cache

#配置Nodejs与TS 配置镜像源
RUN curl -fsSL https://deb.nodesource.com/setup_24.x | bash - \
    && apt-get install -y --no-install-recommends nodejs \
    && apt-get autoremove -y \
    && apt-get clean \
    && npm config set registry https://registry.npmmirror.com --location=global \
    && npm install -g typescript ts-node \
    && npm cache clean --force

# shell 增强: 补全 (bash-completion) 与彩色目录/Git 提示符

RUN apt-get update \
    && apt-get install -y --no-install-recommends bash-completion \
    && apt-get autoremove -y \
    && apt-get clean \
    && printf '%s\n' \
        '' \
        '# bash-completion: 终端窗口(交互式非登录 shell)也启用补全' \
        'if ! shopt -oq posix; then' \
        '    if [ -f /usr/share/bash-completion/bash_completion ]; then' \
        '        . /usr/share/bash-completion/bash_completion' \
        '    elif [ -f /etc/bash_completion ]; then' \
        '        . /etc/bash_completion' \
        '    fi' \
        'fi' \
        >> /etc/bash.bashrc \
    && printf '%s\n' \
        '' \
        '# 使用 Git 自带的提示符函数显示分支和状态, 无需额外美化工具或特殊字体' \
        'if [ -n "${BASH_VERSION:-}" ] && [ -r /usr/lib/git-core/git-sh-prompt ]; then' \
        '    . /usr/lib/git-core/git-sh-prompt' \
        '    PS1='"'"'\[\e[1;32m\]\u@\h\[\e[0m\]:\[\e[1;34m\]\w\[\e[0m\]\[\e[1;33m\]$(__git_ps1 " (%s)")\[\e[0m\]\$ '"'"'' \
        '    GIT_PS1_SHOWDIRTYSTATE=1' \
        '    GIT_PS1_SHOWSTASHSTATE=1' \
        '    GIT_PS1_SHOWUNTRACKEDFILES=1' \
        'fi' \
        >> /root/.bashrc

# AI工具

## PI及其依赖与webui安装
# fd-find ripgrep 为 PI 运行时依赖, Debian 的 fd-find 包二进制名为 fdfind, 软链成 fd 方便 shell 直接调用
RUN apt-get update \
    && apt-get install -y --no-install-recommends fd-find ripgrep \
    && apt-get autoremove -y \
    && apt-get clean \
    && ln -s /usr/bin/fdfind /usr/local/bin/fd \
    && npm install -g @earendil-works/pi-coding-agent \
    && npm install -g @agegr/pi-web \
    && npm cache clean --force
#PI Web 配置 (默认值, SSH 登录 shell 由 entrypoint 桥接写入 /etc/environment, 运行时 -e 可覆盖)
# PI_WEB_PORT 为自定义变量, 不用 PORT (太常见易与其他程序冲突), devbox.sh 启动时以 --port CLI 参数传入
# PI_WEB_ALLOWED_HOSTS 声明额外信任的 Host 名, 通过域名/反代方式访问公网时必须配置, 否则 next 拒绝请求
# PI_WEB_AUTO_RUN 设为 true/1/yes/on 时 entrypoint 启动即自动拉起 pi-web (devbox pi-web restart, 幂等)
ENV PI_WEB_PORT=10001 \
    PI_WEB_HOSTNAME=0.0.0.0 \
    PI_WEB_NO_OPEN=1 \
    PI_WEB_PASSWORD=devbox-pi-web \
    PI_WEB_ALLOWED_HOSTS= \
    PI_WEB_AUTO_RUN=false
## PI插件安装
RUN pi install npm:@xyzensun/pi-sync-pure

# 官方安装器自动选择 Linux amd64/arm64 稳定版, 安装到系统目录以避免 /root 挂载覆盖
RUN set -eux; \
    installer="$(mktemp)"; \
    curl -fsSL --retry 3 -o "$installer" https://herdr.dev/install.sh; \
    HERDR_INSTALL_DIR=/usr/local/bin sh "$installer"; \
    rm -f "$installer"; \
    /usr/local/bin/herdr --version

# 入口脚本 启动时恢复 /root 并注入 git ssh 配置
# devbox 管理 pi-web 与 pi 进程, custom 镜像安装 EasyTier 后也可管理其启停
COPY mac.entrypoint.sh /usr/local/bin/entrypoint.sh
COPY internal-scripts/devbox.sh /usr/local/bin/devbox
RUN chmod +x /usr/local/bin/entrypoint.sh /usr/local/bin/devbox

# 备份 /root，防止 volume 挂载覆盖镜像内文件
RUN set -eux; \
    mkdir -p /root-defaults; \
    cp -a /root/. /root-defaults/

WORKDIR /workspace
EXPOSE 22222 10001
CMD ["/usr/local/bin/entrypoint.sh"]
