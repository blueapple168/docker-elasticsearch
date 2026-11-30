# syntax=docker/dockerfile:1.7
###############################################################################
# 信创基础层：统信 UOS Server 20（1070a，Anolis/CentOS 8 系，glibc 2.28）
#
# 与 redis 仓库完全一致的基础镜像，包管理器是 yum（不是 apt）。
# 这一层只负责把 Elasticsearch 运行所需的系统依赖装齐，供 7.17 / 8.19 共用。
#
# 上游：registry.uniontech.com/uos-server-base/uos-server-20-1070a
# 这里走 ghcr 上的同步副本，与 redis 保持一致，避免每次构建都去连统信源。
###############################################################################

# 用完整镜像引用作 ARG，而不是只给 tag —— 这样 CI 里可以用
# --build-arg BASE_IMAGE=<任意仓库>/uos-server-20-1070a:latest 指到别的镜像源，
# 不会被写死的 ghcr.io/blueapple168 前缀卡住。
ARG BASE_IMAGE=ghcr.io/blueapple168/uos-server-20-1070a:latest
FROM ${BASE_IMAGE}

# ARG 在 FROM 之后失效，重新声明供 LABEL 展开
ARG BASE_IMAGE

LABEL maintainer="blueapple" \
      description="Elasticsearch base layer on UOS Server 20 1070a" \
      org.opencontainers.image.base.name="registry.uniontech.com/uos-server-base/uos-server-20-1070a:latest" \
      org.opencontainers.image.title="es-base" \
      os="UOS Server 20" \
      os.version="1070a"

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

ENV TZ=Asia/Shanghai \
    LANG=C.UTF-8

RUN set -eux; \
    echo "${TZ}" > /etc/timezone; \
    : "=== 统信源里的 \$StateMode 变量需替换成具体值，否则 yum makecache 报错 ===" ; \
    sed -i 's/\$StateMode/ufu/g' /etc/yum.repos.d/UnionTechOS.repo; \
    : "=== yum 网络调优：默认 timeout=30s / minrate=1000 在低速链路容易中断 ===" ; \
    if [ -f /etc/yum.conf ]; then \
        sed -i '/^[ \t]*\(timeout\|minrate\|retries\)=/d' /etc/yum.conf 2>/dev/null || true; \
        if grep -q '^\[main\]' /etc/yum.conf; then \
            sed -i '/^\[main\]/a timeout=300\nminrate=100\nretries=10' /etc/yum.conf; \
        else \
            printf '\n[main]\ntimeout=300\nminrate=100\nretries=10\n' >> /etc/yum.conf; \
        fi; \
    fi; \
    : "=== 安装依赖：对齐官方 Dockerfile 的 10 次重试，内网源抖动时不会一次失败就废掉整个构建 ===" ; \
    exit_code=1; \
    for iter in 1 2 3 4 5 6 7 8 9 10; do \
        if yum makecache && yum install -y --setopt=install_weak_deps=false --nogpgcheck --nodocs \
                --setopt=timeout=300 --setopt=minrate=100 \
                ca-certificates curl nc shadow-utils tar gzip unzip zip findutils procps-ng tzdata; then \
            exit_code=0; break; \
        else \
            exit_code=$?; \
            echo "yum 安装失败（第 ${iter} 次），10 秒后重试" >&2; \
            sleep 10; \
        fi; \
    done; \
    [ "${exit_code}" -eq 0 ] || exit "${exit_code}"; \
    yum clean all; \
    rm -rf /var/cache/yum /tmp/* /var/tmp/*

# 记录基础系统标识，便于运行期排查
RUN set -eux; \
    { \
      echo "base_os=uos-server-20-1070a"; \
      echo "glibc=$(ldd --version 2>/dev/null | head -1 | awk '{print $NF}')"; \
      echo "build_date=$(date -u +%Y-%m-%dT%H:%M:%SZ)"; \
    } > /etc/es-base-release; \
    cat /etc/es-base-release
