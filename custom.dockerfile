# 以 GHCR 预构建镜像为基础, 叠加自定义工具与 entrypoint, 不重复构建完整镜像
FROM ghcr.io/xyzensun/devbox-linux:latest

# 网络工具 EasyTier: 预装 core 与 cli 但不随容器启动 需要时用 devbox easytier start 拉起
# 版本固定便于镜像可复现 升级时改这个 ARG
# 配置文件不预置 由使用者自行编写 /root/easytier/config/config.toml 避免网络密钥进入镜像层
ARG EASYTIER_VERSION=2.6.4
# EASYTIER_AUTO_RUN 设为 true/1/yes/on 时 entrypoint 启动即自动拉起 (devbox easytier restart 幂等)
ENV EASYTIER_AUTO_RUN=false
RUN set -eux; \
    arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
        amd64) easytier_asset="x86_64" ;; \
        arm64) easytier_asset="aarch64" ;; \
        *) echo "不支持的架构: $arch" >&2; exit 1 ;; \
    esac; \
    wget -q -O /tmp/easytier.zip "https://github.com/EasyTier/EasyTier/releases/download/v${EASYTIER_VERSION}/easytier-linux-${easytier_asset}-v${EASYTIER_VERSION}.zip"; \
    unzip -q -o /tmp/easytier.zip -d /tmp/easytier; \
    install -m 0755 "/tmp/easytier/easytier-linux-${easytier_asset}/easytier-core" /usr/local/bin/; \
    install -m 0755 "/tmp/easytier/easytier-linux-${easytier_asset}/easytier-cli" /usr/local/bin/; \
    rm -rf /tmp/easytier /tmp/easytier.zip

# crane 直接访问镜像仓库, 无需 Docker daemon; 只安装 crane, 不带其他工具
RUN set -eux; \
    case "$(dpkg --print-architecture)" in \
        amd64) crane_arch=x86_64 ;; \
        arm64) crane_arch=arm64 ;; \
        *) echo '不支持的 crane 架构' >&2; exit 1 ;; \
    esac; \
    curl -fsSL -o /tmp/crane.tar.gz \
        "https://github.com/google/go-containerregistry/releases/latest/download/go-containerregistry_Linux_${crane_arch}.tar.gz"; \
    tar -xzf /tmp/crane.tar.gz -C /tmp crane; \
    install -m 0755 /tmp/crane /usr/local/bin/crane; \
    rm -f /tmp/crane.tar.gz /tmp/crane

# tshark 是 Wireshark 的命令行前端, 用于解析 pcap 与容器内实时抓包
# wireshark-common 默认会询问是否给 dumpcap 加 setuid 以允许非 root 抓包, 容器内固定以 root 运行
# 因此预置为 false 跳过交互提问, 也避免在镜像里留下可提权的 setuid 二进制
RUN echo 'wireshark-common wireshark-common/install-setuid boolean false' | debconf-set-selections \
    && apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends tshark \
    && apt-get clean \
    && tshark --version | head -1

# devbox 管理脚本随本仓库修正更新: easytier 日志改走 EasyTier 原生文件日志并在运行期间自动轮转,
# 修复旧版控制台重定向日志只在 start 前检查大小、运行期间无限增长的问题
COPY internal-scripts/devbox.sh /usr/local/bin/devbox

# 自定义 entrypoint 装到独立路径 不覆盖原镜像的 /usr/local/bin/entrypoint.sh
# 由自定义脚本在执行完机器特有逻辑后委托原 entrypoint
COPY custom.entrypoint.sh /usr/local/bin/custom-entrypoint.sh
RUN chmod +x /usr/local/bin/custom-entrypoint.sh /usr/local/bin/devbox

EXPOSE 10010/tcp 10010/udp

# 覆盖基础镜像的 CMD 改为启动自定义 entrypoint
CMD ["/usr/local/bin/custom-entrypoint.sh"]
