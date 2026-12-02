#!/usr/bin/env bash
# 为独立 Linux 开发机安装与镜像一致的工具, 保留宿主机的 SSH 和服务启动策略.
set -Eeuo pipefail

usage() {
    cat <<'EOF'
用法: sudo -H bash install-host.sh [--base-only]

默认安装基础工具与 custom 扩展, 供 root 用户使用.
  --base-only  跳过 EasyTier, crane 和 tshark
  -h, --help   显示帮助, 不安装任何内容

支持 Debian 13 / Ubuntu 24.04, amd64 / arm64.
服务安装后不启动, 使用 devbox pi-web start 或 devbox easytier start 手动启动.
可用 EASYTIER_VERSION 覆盖默认版本 2.6.4.
EOF
}

# 参数和运行环境在任何系统修改之前检查, 避免在不支持的系统上安装一半.
preflight() {
    install_custom=true
    while (($#)); do
        case "$1" in
            --base-only) install_custom=false ;;
            -h|--help) usage; exit 0 ;;
            *) printf '未知参数: %s\n' "$1" >&2; usage >&2; exit 1 ;;
        esac
        shift
    done
    [[ $EUID == 0 ]] || fail '请使用 sudo -H bash install-host.sh, 或以 root 执行.'
    [[ ${HOME:-} == /root ]] || fail '脚本配置写入 /root, 请使用 sudo -H 或 root 登录 shell.'
    [[ $(uname -s) == Linux && -r /etc/os-release ]] || fail '只支持 Linux.'
    # shellcheck disable=SC1091
    . /etc/os-release
    case "$ID:$VERSION_ID" in
        debian:13|ubuntu:24.04) ;;
        *) fail "不支持的系统: $ID $VERSION_ID. 支持 Debian 13 / Ubuntu 24.04." ;;
    esac
    # NodeSource 的 nodejs 自带开发头文件, 与发行版 libnode-dev 的文件归属冲突.
    # 提前拒绝, 让已有开发机先完成迁移, 不在安装途中自动删除用户的软件包.
    if dpkg-query -W -f='${Status}\n' libnode-dev 2>/dev/null | grep -qx 'install ok installed'; then
        fail '检测到 libnode-dev, 与 NodeSource Node.js 24 冲突. 请先确认依赖并手动移除 libnode-dev 后重跑.'
    fi
    arch=$(dpkg --print-architecture)
    case "$arch" in
        amd64) release_arch=x86_64; easytier_arch=x86_64 ;;
        arm64) release_arch=arm64; easytier_arch=aarch64 ;;
        *) fail "不支持的架构: $arch" ;;
    esac
    script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
    [[ -f "$script_dir/internal-scripts/devbox.sh" ]] || fail '请克隆完整仓库后运行, 需要 internal-scripts/devbox.sh.'
    easytier_version=${EASYTIER_VERSION:-2.6.4}
    [[ $easytier_version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail 'EASYTIER_VERSION 必须是 x.y.z 格式.'
}

log() { printf '[devbox] %s\n' "$*"; }
fail() { printf '[devbox] 错误: %s\n' "$*" >&2; exit 1; }

# 所有下载先写临时文件, 网络失败时不截断现有配置或二进制.
download() {
    curl --fail --silent --show-error --location --retry 3 --connect-timeout 15 \
        --output "$2" "$1"
}

# 从上游 release 获取校验和, 校验精确匹配的文件名后才解包.
verify_checksum() {
    local directory=$1 asset=$2 checksums=$3 checksum
    checksum=$(awk -v asset="$asset" '$2 == asset || $2 == "*" asset {print $1 "  " asset}' "$directory/$checksums")
    [[ -n $checksum ]] || fail "未找到 $asset 的校验和."
    (cd "$directory" && printf '%s\n' "$checksum" | sha256sum --check --strict -)
}

install_system_packages() {
    log '安装系统工具与 Python, 保留系统 Python 的 PEP 668 限制.'
    apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        ca-certificates curl git jq nano tmux unzip zip vim wget \
        bash-completion fd-find ripgrep procps xz-utils build-essential pkg-config \
        python3 python3-pip python3-venv
    # 已有 ssh 客户端不主动升级, 避免精确版本依赖连带升级并重启 sshd.
    if ! dpkg-query -W -f='${Status}\n' openssh-client 2>/dev/null | grep -qx 'install ok installed'; then
        DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends openssh-client
    fi
    if ! command -v fd >/dev/null 2>&1; then
        ln -s /usr/bin/fdfind /usr/local/bin/fd
    fi

    log '通过 GitHub 官方 apt 源安装 gh.'
    install -d -m 0755 /etc/apt/keyrings
    download https://cli.github.com/packages/githubcli-archive-keyring.gpg "$work_dir/githubcli.gpg"
    install -m 0644 "$work_dir/githubcli.gpg" /etc/apt/keyrings/githubcli-archive-keyring.gpg
    printf 'deb [arch=%s signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main\n' \
        "$arch" > /etc/apt/sources.list.d/github-cli.list
    apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends gh
}

install_lazygit() {
    local directory="$work_dir/lazygit" version asset release_url
    mkdir -p "$directory"
    log '安装 lazygit 最新稳定版.'
    download https://api.github.com/repos/jesseduffield/lazygit/releases/latest "$directory/release.json"
    version=$(jq -er '.tag_name | capture("^v(?<version>[0-9]+\\.[0-9]+\\.[0-9]+)$").version' "$directory/release.json")
    asset="lazygit_${version}_linux_${release_arch}.tar.gz"
    release_url="https://github.com/jesseduffield/lazygit/releases/download/v${version}"
    download "$release_url/$asset" "$directory/$asset"
    download "$release_url/checksums.txt" "$directory/checksums.txt"
    verify_checksum "$directory" "$asset" checksums.txt
    tar -xzf "$directory/$asset" -C "$directory" lazygit
    install -m 0755 "$directory/lazygit" /usr/local/bin/lazygit
    install -d -m 0755 /root/.config/lazygit
    if [[ ! -e /root/.config/lazygit/config.yml ]]; then
        printf 'gui:\n  language: zh-CN\n' > /root/.config/lazygit/config.yml
    fi
}

install_go() {
    local archive checksum version go_stage
    log '安装 Go 最新稳定版与 gopls, dlv, staticcheck.'
    download 'https://go.dev/dl/?mode=json' "$work_dir/go.json"
    read -r version archive checksum < <(jq -er --arg arch "$arch" \
        '[.[] | select(.stable)][0] | .version as $version | .files[] |
        select(.os == "linux" and .arch == $arch and .kind == "archive") |
        [$version, .filename, .sha256] | @tsv' "$work_dir/go.json")
    [[ -n $version && -n $archive && -n $checksum ]] || fail 'Go 下载信息不完整.'
    if [[ ! -x /usr/local/go/bin/go ]] || [[ $(/usr/local/go/bin/go version) != "go version $version linux/$arch" ]]; then
        download "https://go.dev/dl/$archive" "$work_dir/$archive"
        (cd "$work_dir" && printf '%s  %s\n' "$checksum" "$archive" | sha256sum --check --strict -)
        # 在同一文件系统解包后替换, 保留旧目录直到切换完成, 避免混合两个 Go 版本的文件.
        go_stage=$(mktemp -d /usr/local/.devbox-go.XXXXXX)
        if ! tar -xzf "$work_dir/$archive" -C "$go_stage"; then
            rm -rf -- "$go_stage"
            fail 'Go 解包失败, 原安装未修改.'
        fi
        if [[ -e /usr/local/go ]]; then
            mv /usr/local/go "$go_stage/previous"
        fi
        if ! mv "$go_stage/go" /usr/local/go; then
            if [[ -e "$go_stage/previous" ]]; then mv "$go_stage/previous" /usr/local/go; fi
            fail "Go 切换失败, 临时目录: $go_stage"
        fi
        rm -rf -- "$go_stage"
    fi
    export GOPATH=/root/go
    export PATH="/usr/local/go/bin:/usr/local/bin:/usr/bin:/bin:$PATH:/root/go/bin:/root/.local/bin"
    /usr/local/go/bin/go env -w GOPROXY=https://goproxy.cn,direct
    /usr/local/go/bin/go install golang.org/x/tools/gopls@latest
    /usr/local/go/bin/go install github.com/go-delve/delve/cmd/dlv@latest
    /usr/local/go/bin/go install honnef.co/go/tools/cmd/staticcheck@latest
}

install_node_tools() {
    log '通过 NodeSource 安装 Node.js 24, 安装 TypeScript, pi 与 pi-web.'
    download https://deb.nodesource.com/setup_24.x "$work_dir/nodesource.sh"
    bash "$work_dir/nodesource.sh"
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends nodejs
    hash -r
    node -e 'if (Number(process.versions.node.split(".")[0]) < 24) process.exit(1)' \
        || fail 'PATH 中的其他 Node.js 覆盖了系统 Node.js 24, 请检查 /usr/local/bin/node.'
    npm config set registry https://registry.npmmirror.com --location=user
    # 分批安装, 降低同时解析 pi 与 pi-web 依赖时的内存峰值.
    npm install -g --prefix /usr/local typescript ts-node
    npm install -g --prefix /usr/local @earendil-works/pi-coding-agent
    npm install -g --prefix /usr/local @agegr/pi-web
    # 插件写入 root 的个人配置, 避免安装时所在仓库影响配置范围.
    (cd /root && /usr/local/bin/pi install npm:@xyzensun/pi-sync-pure)
    python3 -m pip config --user set global.index-url https://mirrors.aliyun.com/pypi/simple/
    download https://herdr.dev/install.sh "$work_dir/herdr.sh"
    HERDR_INSTALL_DIR=/usr/local/bin sh "$work_dir/herdr.sh"
}

install_custom_tools() {
    local directory="$work_dir/custom" asset release_url version
    mkdir -p "$directory"
    log "安装 EasyTier $easytier_version, 不创建网络配置或启动组网."
    asset="easytier-linux-${easytier_arch}-v${easytier_version}"
    download "https://github.com/EasyTier/EasyTier/releases/download/v${easytier_version}/${asset}.zip" "$directory/easytier.zip"
    unzip -q "$directory/easytier.zip" -d "$directory"
    install -m 0755 "$directory/easytier-linux-$easytier_arch/easytier-core" /usr/local/bin/easytier-core
    install -m 0755 "$directory/easytier-linux-$easytier_arch/easytier-cli" /usr/local/bin/easytier-cli

    log '安装 crane 最新稳定版.'
    download https://api.github.com/repos/google/go-containerregistry/releases/latest "$directory/release.json"
    version=$(jq -er '.tag_name | select(test("^v[0-9]+\\.[0-9]+\\.[0-9]+$"))' "$directory/release.json")
    release_url="https://github.com/google/go-containerregistry/releases/download/$version"
    asset="go-containerregistry_Linux_${release_arch}.tar.gz"
    download "$release_url/$asset" "$directory/$asset"
    download "$release_url/checksums.txt" "$directory/checksums.txt"
    verify_checksum "$directory" "$asset" checksums.txt
    tar -xzf "$directory/$asset" -C "$directory" crane
    install -m 0755 "$directory/crane" /usr/local/bin/crane

    # 保持 custom 镜像的非 setuid 策略, 不授予普通用户额外抓包权限.
    printf 'wireshark-common wireshark-common/install-setuid boolean false\n' | debconf-set-selections
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends tshark
}

configure_host() {
    log '配置 root 的工具环境, 安装 devbox 服务管理命令.'
    install -d -m 0755 /etc/devbox /etc/profile.d
    # 只在首次安装生成密码, 重跑时保留自定义端口, 密码和域名配置.
    if [[ ! -e /etc/devbox/host.env ]]; then
        (
            umask 077
            {
                printf 'PI_WEB_PORT=10001\nPI_WEB_HOSTNAME=0.0.0.0\nPI_WEB_NO_OPEN=1\nPI_WEB_ALLOWED_HOSTS=\n'
                printf 'PI_WEB_PASSWORD=%s\n' "$(python3 -c 'import secrets; print(secrets.token_hex(24))')"
            } > /etc/devbox/host.env
        )
    fi
    chmod 0600 /etc/devbox/host.env
    cat > /etc/profile.d/devbox.sh <<'EOF'
# root 的登录环境与 devbox 命令使用同一配置, 不覆盖 /etc/environment.
if [ "$(id -u)" = 0 ]; then
    export GOPATH=/root/go
    export PATH="/usr/local/go/bin:/usr/local/bin:$PATH:/root/go/bin:/root/.local/bin"
    if [ -r /etc/devbox/host.env ]; then
        set -a
        . /etc/devbox/host.env
        set +a
    fi
fi
EOF
    install -m 0755 "$script_dir/internal-scripts/devbox.sh" /usr/local/bin/devbox
    # 交互式非登录 Bash 不读取 profile.d, 只添加一次加载语句.
    touch /root/.bashrc
    if ! grep -qF '# devbox host environment' /root/.bashrc; then
        cat >> /root/.bashrc <<'EOF'

# devbox host environment
if [ -r /etc/profile.d/devbox.sh ]; then
    . /etc/profile.d/devbox.sh
fi
if ! shopt -oq posix && [ -r /usr/share/bash-completion/bash_completion ]; then
    . /usr/share/bash-completion/bash_completion
fi
# 使用 Git 自带提示符, 让宿主机与镜像的目录和分支显示一致.
if [ -r /usr/lib/git-core/git-sh-prompt ]; then
    . /usr/lib/git-core/git-sh-prompt
    PS1='\[\e[1;32m\]\u@\h\[\e[0m\]:\[\e[1;34m\]\w\[\e[0m\]\[\e[1;33m\]$(__git_ps1 " (%s)")\[\e[0m\]\$ '
    GIT_PS1_SHOWDIRTYSTATE=1
    GIT_PS1_SHOWSTASHSTATE=1
    GIT_PS1_SHOWUNTRACKEDFILES=1
fi
EOF
    fi
}

# 安装完成后检查关键命令可执行, 不启动网络服务或清理用户已有缓存.
verify_installation() {
    log '验证基础工具.'
    go version
    node --version
    npm --version
    python3 --version
    gh --version
    lazygit --version
    herdr --version
    pi --version
    for tool in pi-web tsc ts-node gopls dlv staticcheck tmux rg fd devbox; do
        command -v "$tool" >/dev/null || fail "安装后找不到命令: $tool"
    done
    if "$install_custom"; then
        easytier-core --version
        easytier-cli --version
        crane version
        tshark --version
    fi
}

main() {
    preflight "$@"
    # 锁住完整安装过程, 避免并行实例交叉替换二进制或重复写配置.
    exec 9>/run/lock/devbox-install.lock
    flock -n 9 || fail '另一个 devbox 安装进程正在运行.'
    # 云主机可能把 /tmp 挂成小容量 tmpfs, Go 编译与 npm 解包使用磁盘上的临时目录.
    work_dir=$(mktemp -d /var/tmp/devbox-install.XXXXXX)
    export TMPDIR="$work_dir"
    trap 'rm -rf -- "$work_dir"' EXIT
    trap 'printf "[devbox] 安装失败, 行号: %s. 修复后可重新执行.\n" "$LINENO" >&2' ERR
    install -d -m 0755 /usr/local/bin
    install_system_packages
    install_lazygit
    install_go
    install_node_tools
    if "$install_custom"; then install_custom_tools; fi
    configure_host
    verify_installation
    log '安装完成. 重新登录 root 或执行 source /etc/profile.d/devbox.sh 后使用 pi / herdr / tmux.'
    log 'pi-web 未启动. 密码和监听配置: /etc/devbox/host.env (仅 root 可读).'
    log '手动启动: devbox pi-web start. 日志: /root/.pi-web.log.'
    if "$install_custom"; then
        log 'EasyTier 未启动. 创建 /root/easytier/config/config.toml 后执行 devbox easytier start.'
    fi
}

main "$@"
