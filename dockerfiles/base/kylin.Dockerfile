# syntax=docker/dockerfile:1.7
###############################################################################
# 信创基础层：银河麒麟高级服务器操作系统 V11 2503（minimal 层，glibc 2.38）
#
# 与 redis 仓库完全一致的基础镜像。选 minimal 是为了体积小，代价是缺
# tar/gzip/xz/useradd 等基础包，必须在这一层补齐。
#
# V11 2503 的包管理器是 dnf5，且不认 --nogpgcheck（只认 --no-gpgchecks），
# 所以这里按 dnf5 -> dnf -> microdnf -> yum 顺序探测，不写死单一命令。
#
# 上游：cr.kylinos.cn/kylin/kylin-server-minimal:v11-2503
###############################################################################

ARG BASE_IMAGE_REPO=cr.kylinos.cn/kylin/kylin-server-minimal
ARG BASE_IMAGE_TAG=v11-2503
FROM ${BASE_IMAGE_REPO}:${BASE_IMAGE_TAG}

# ARG 在 FROM 之后失效，重新声明供 LABEL 展开
ARG BASE_IMAGE_REPO
ARG BASE_IMAGE_TAG

LABEL maintainer="blueapple" \
      description="Elasticsearch base layer on Kylin Linux Advanced Server V11" \
      org.opencontainers.image.base.name="${BASE_IMAGE_REPO}:${BASE_IMAGE_TAG}" \
      org.opencontainers.image.title="es-base" \
      os="Kylin Linux Advanced Server" \
      os.version="${BASE_IMAGE_TAG}"

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

ENV TZ=Asia/Shanghai \
    LANG=C.UTF-8

RUN set -euxo pipefail; \
    echo "${TZ}" > /etc/timezone; \
    \
    : "=== 包管理器探测（Kylin V11 是 dnf5，不写死单一命令） ===" ; \
    PKG_MGR=""; \
    for m in dnf5 dnf microdnf yum; do \
        if command -v "$m" >/dev/null 2>&1; then PKG_MGR="$(command -v "$m")"; break; fi; \
        for d in /usr/bin /bin /usr/sbin /sbin; do \
            if [ -x "${d}/${m}" ]; then PKG_MGR="${d}/${m}"; break 2; fi; \
        done; \
    done; \
    if [ -z "$PKG_MGR" ]; then echo "ERROR: 未找到可用的包管理器 (dnf5/dnf/microdnf/yum)" >&2; exit 1; fi; \
    echo "==> 使用包管理器: ${PKG_MGR}"; \
    \
    : "=== 逐包兜底安装：批量失败时能定位到具体缺哪个包 ===" ; \
    install_any() { \
        for p in "$@"; do \
            if "$PKG_MGR" install -y --setopt=install_weak_deps=False "$p" >/dev/null 2>&1; then \
                echo "  installed: $p"; return 0; \
            fi; \
        done; \
        echo "  WARN: 候选包均未安装成功: $*" >&2; return 0; \
    }; \
    \
    : "=== minimal 层缺这些基础包，必须显式装 ===" ; \
    HARD_PKGS="tar gzip xz curl ca-certificates shadow-utils procps-ng findutils coreutils bash tzdata"; \
    : "=== minimal 层缺这些基础包，必须显式装；外层套 10 次重试（对齐官方 Dockerfile） ===" ; \
    HARD_PKGS="tar gzip xz curl ca-certificates shadow-utils procps-ng findutils coreutils bash tzdata"; \
    exit_code=1; \
    for iter in 1 2 3 4 5 6 7 8 9 10; do \
        if "$PKG_MGR" install -y --setopt=install_weak_deps=False $HARD_PKGS; then \
            exit_code=0; break; \
        else \
            exit_code=$?; \
            echo "批量安装失败（第 ${iter} 次），10 秒后重试" >&2; \
            sleep 10; \
        fi; \
    done; \
    if [ "${exit_code}" -ne 0 ]; then \
        echo "WARN: 批量安装 10 次均失败，改为逐包安装以定位缺包" >&2; \
        for _p in $HARD_PKGS; do install_any "$_p"; done; \
    fi; \
    install_any nc netcat nmap-ncat; \
    \
    : "=== 命令自检：缺任何一个后续构建都会莫名其妙地失败 ===" ; \
    for c in tar gzip curl sha256sum find awk sed grep useradd groupadd getent; do \
        command -v "$c" >/dev/null 2>&1 \
            || { echo "ERROR: 缺少命令 ${c}，请确认麒麟仓库源可用" >&2; exit 1; }; \
    done; \
    \
    "$PKG_MGR" clean all || true; \
    rm -rf /var/cache/dnf /var/cache/yum /tmp/* /var/tmp/*

# 记录基础系统标识，便于运行期排查
RUN set -eux; \
    { \
      echo "base_os=kylin-v11-2503"; \
      echo "glibc=$(ldd --version 2>/dev/null | head -1 | awk '{print $NF}')"; \
      echo "build_date=$(date -u +%Y-%m-%dT%H:%M:%SZ)"; \
    } > /etc/es-base-release; \
    cat /etc/es-base-release
