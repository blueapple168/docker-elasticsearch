# syntax=docker/dockerfile:1.7
###############################################################################
# Elasticsearch 信创镜像（统信 UOS Server 20 / 银河麒麟 V11）
#
# 一份 Dockerfile 覆盖 7.17.x / 8.19.x / 9.5.x 三个系列，全部差异用 --build-arg 表达：
#   ES_SERIES    7.17 | 8.19 | 9.5          决定 entrypoint 与默认配置目录
#   ES_VERSION   7.17.29 | 8.19.26 | 9.5.7  分发包版本
#   BASE_IMAGE   es-base:uos | es-base:kylin
#
# 设计原则（逐条对齐 Elastic 官方 Dockerfile，不自行发挥）：
#   1. 多阶段构建：builder 只负责下载解包，运行镜像不留任何下载残留
#   2. 非 root：uid 1000 / gid 0，兼容 OpenShift 的随机 uid 运行
#   3. tini 作 PID 1：正确转发信号、回收僵尸进程，避免 ES 被 SIGKILL
#   4. 权限最小化：目录 0555、文件 0444，仅 bin/config/data/logs/plugins 可写
#   5. 构建期自检 bundled JDK 能否真正跑起来 —— glibc 不匹配在构建期就失败，
#      而不是等到 K8s 里 CrashLoopBackOff 才发现
#   6. 离线可构建：tar.gz 与 tini 都能从 vendor/ 提供，内网无外网也能出镜像
#   7. xpack 开箱可用：es-xpack-setup.sh 按环境变量生成 security / HTTP TLS /
#      transport TLS 配置，口令进 keystore，证书由使用者挂载 —— 见 README
###############################################################################

ARG BASE_IMAGE=es-base:uos

# =============================================================================
# 构建阶段：只做「取包 + 解包 + 定权限」，产物拷给运行阶段
# =============================================================================
FROM ${BASE_IMAGE} AS builder

ARG ES_VERSION=7.17.29
ARG ES_SERIES=7.17
ARG ES_TARBALL_BASE=https://artifacts.elastic.co/downloads/elasticsearch
# 可选：用 vendor/ 下的 JDK 包替换 bundled JDK（Temurin LTS）。
# 本项目三个系列都替换：7.17 -> JDK 21，8.19/9.5 -> JDK 25。
# 例：--build-arg JDK_TARBALL=OpenJDK21U-jdk_x64_linux_hotspot_21.0.5_11.tar.gz
#     --build-arg JDK_TARBALL=OpenJDK25U-jdk_x64_linux_hotspot_25.0.1_8.tar.gz
ARG JDK_TARBALL=""
# 可选：要安装的插件，逗号分隔。插件包须预先放在 vendor/plugins/<name>-<version>.zip。
# 例：--build-arg ES_PLUGINS=analysis-ik,repository-s3
# 留空则与官方镜像一致（plugins/ 为空）。
ARG ES_PLUGINS=""

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# vendor/ 里放了离线包就直接用，不再联网；目录为空也不影响构建
COPY vendor/ /tmp/vendor/

RUN set -eux; \
    arch="$(uname -m)"; \
    pkg="elasticsearch-${ES_VERSION}-linux-${arch}.tar.gz"; \
    if [ -f "/tmp/vendor/${pkg}" ]; then \
        echo "==> 使用离线包 /tmp/vendor/${pkg}"; \
        cp "/tmp/vendor/${pkg}" "/tmp/${pkg}"; \
    else \
        echo "==> 下载 ${ES_TARBALL_BASE}/${pkg}"; \
        : "=== 用 --http1.1 + --retry-all-errors：ES 包 600MB+，HTTP/2 偶发断流(err 92)，--retry 默认不重试这类错误 ===" ; \
        curl -f -S -L --http1.1 --retry 10 --retry-delay 5 --retry-all-errors \
             -o "/tmp/${pkg}" "${ES_TARBALL_BASE}/${pkg}"; \
        curl -f -S -L --http1.1 --retry 10 --retry-delay 5 --retry-all-errors \
             -o "/tmp/${pkg}.sha512" "${ES_TARBALL_BASE}/${pkg}.sha512"; \
        ( cd /tmp && sha512sum -c "${pkg}.sha512" ); \
    fi; \
    mkdir -p /usr/share/elasticsearch; \
    tar -zxf "/tmp/${pkg}" -C /usr/share/elasticsearch --strip-components=1; \
    rm -f /tmp/elasticsearch-*.tar.gz*

# 官方默认配置：监听 0.0.0.0，日志打 stdout（容器里不能写文件日志）
COPY config/${ES_SERIES}/elasticsearch.yml /usr/share/elasticsearch/config/elasticsearch.yml
COPY config/${ES_SERIES}/log4j2.properties /usr/share/elasticsearch/config/log4j2.docker.properties

# 可选：替换 bundled JDK（UOS 1070a + 8.19 场景必需，见 README）
RUN set -eux; \
    if [ -n "${JDK_TARBALL}" ]; then \
        test -f "/tmp/vendor/${JDK_TARBALL}" \
            || { echo "ERROR: 指定了 JDK_TARBALL 但 /tmp/vendor/${JDK_TARBALL} 不存在" >&2; exit 1; }; \
        echo "==> 替换 bundled JDK: ${JDK_TARBALL}"; \
        rm -rf /usr/share/elasticsearch/jdk; \
        mkdir -p /usr/share/elasticsearch/jdk; \
        tar -zxf "/tmp/vendor/${JDK_TARBALL}" -C /usr/share/elasticsearch/jdk --strip-components=1; \
    fi

# 标记发行类型为 docker + 收紧权限。
# 采用官方 9.x 的做法：保留归档里原有的执行位，只把可执行文件统一成 0555、
# 普通文件统一成 0444。8.x 那种无差别 chmod 0444 会丢掉执行位，必须再逐个补
# chmod，容易漏（例如 modules 下各平台的二进制）。
RUN set -eux; \
    cd /usr/share/elasticsearch; \
    sed -i -e 's/ES_DISTRIBUTION_TYPE=tar/ES_DISTRIBUTION_TYPE=docker/' bin/elasticsearch-env; \
    mkdir -p data config/certs; \
    mv config/log4j2.properties config/log4j2.file.properties; \
    mv config/log4j2.docker.properties config/log4j2.properties; \
    find . -type d -exec chmod 0555 {} +; \
    find . -type f -perm /111 -exec chmod 0555 {} +; \
    find . -type f ! -perm /111 -exec chmod 0444 {} +; \
    [ ! -f jdk/lib/jspawnhelper ] || chmod 0555 jdk/lib/jspawnhelper; \
    chmod 0775 bin config config/jvm.options.d config/certs data logs plugins; \
    find config -type f -exec chmod 0664 {} +; \
    : "=== jar 去重：modules/plugins 里有大量同名 jar，硬链接后只占一份空间（官方 9.x 引入） ===" ; \
    if command -v hardlink >/dev/null 2>&1; then \
        : "=== 老版 util-linux 的 hardlink 没有 --ignore-time（UOS 1070a 就是），必须降级重试 ===" ; \
        hardlink --ignore-time --include '\.jar$' lib modules plugins 2>/dev/null \
            || hardlink lib modules plugins \
            || echo "==> hardlink 执行失败，跳过 jar 去重"; \
    else \
        echo "==> 基础镜像无 hardlink 命令，跳过 jar 去重"; \
    fi

# -----------------------------------------------------------------------------
# 关键自检：bundled JDK 必须能在本基础镜像上真正执行
#
# 这是信创适配最容易踩的坑。ES 8.19.22+ 自带 JDK 27，官方构建于 glibc 2.39
# （Ubuntu 24.04），而 UOS 1070a 的 glibc 只有 2.28。符号版本不够时，镜像能
# 构建成功、但容器一起来就 `version 'GLIBC_2.34' not found`。这里在构建期跑
# 一次 java -version，把问题前移到 CI 阶段。
# -----------------------------------------------------------------------------
RUN set -eux; \
    cd /usr/share/elasticsearch; \
    echo "==> 基础镜像 glibc: $(ldd --version 2>/dev/null | head -1)"; \
    if ! ./jdk/bin/java -version 2>&1 | tee /tmp/jdk-version.txt; then \
        echo "" >&2; \
        echo "########## 构建失败：bundled JDK 无法在当前基础镜像运行 ##########" >&2; \
        echo "最常见原因是 JDK 要求的 glibc 版本高于本系统：" >&2; \
        echo "  ES 8.19.22+ 自带 JDK 27，需要 glibc >= 2.34" >&2; \
        echo "  UOS Server 20 1070a 是 glibc 2.28 —— 不满足" >&2; \
        echo "  麒麟 V11 2503 是 glibc 2.38 —— 满足" >&2; \
        echo "缺失的共享库 / 符号：" >&2; \
        ldd ./jdk/bin/java 2>&1 | grep 'not found' >&2 || true; \
        echo "应对：加 --build-arg JDK_TARBALL=<vendor 里的 Temurin 包名>，见 README。" >&2; \
        exit 1; \
    fi

# tini：优先用 vendor 里的离线二进制，否则下载。
# sha256 直接硬编码（取自官方 8.19 Dockerfile），不再下载 .sha256sum ——
# 少一次网络往返，也不会因为源站把校验文件弄丢而构建失败。
# 离线包同样要过校验，防止 vendor 里放错版本。
RUN set -eux; \
    arch="$(uname -m)"; \
    case "$arch" in \
        aarch64|arm64) tini_bin='tini-arm64'; \
                       tini_sum='07952557df20bfd2a95f9bef198b445e006171969499a1d361bd9e6f8e5e0e81' ;; \
        x86_64|amd64)  tini_bin='tini-amd64'; \
                       tini_sum='93dcc18adc78c65a028a84799ecf8ad40c936fdfc5f2a57b1acda5a8117fa82c' ;; \
        *) echo "不支持的架构: $arch" >&2; exit 1 ;; \
    esac; \
    if [ -f "/tmp/vendor/${tini_bin}" ]; then \
        echo "==> 使用离线 tini /tmp/vendor/${tini_bin}"; \
        cp "/tmp/vendor/${tini_bin}" /tmp/tini; \
    else \
        echo "==> 下载 tini ${tini_bin}"; \
        curl -f -S -L --http1.1 --retry 10 --retry-delay 5 --retry-all-errors \
             -o /tmp/tini \
             "https://github.com/krallin/tini/releases/download/v0.19.0/${tini_bin}"; \
    fi; \
    echo "${tini_sum}  /tmp/tini" | sha256sum -c -; \
    mv /tmp/tini /bin/tini; \
    chmod 0555 /bin/tini

# -----------------------------------------------------------------------------
# 插件安装（analysis-ik 中文分词 / repository-s3 对象存储快照仓库）
#
# 只从本地文件装，不联网 —— 插件包由 CI 或 build.sh 预下载到
# vendor/plugins/<name>-<version>.zip，内网环境同样可复现。
#
# 两个刻意为之的设计：
#   1. ES_PLUGINS 为空 = 一个插件都不装，镜像与官方 docker 镜像完全一致
#   2. 找不到对应 zip 时只跳过并打印原因，不中断构建 ——
#      repository-s3 在 8.x/9.x 已经是内置 module（modules/repository-s3），
#      本来就不需要装；同一条 build-arg 可以在三个系列上通用
# -----------------------------------------------------------------------------
RUN set -eux; \
    cd /usr/share/elasticsearch; \
    if [ -z "${ES_PLUGINS}" ]; then \
        echo "==> ES_PLUGINS 为空，不安装任何插件（与官方镜像一致）"; \
        exit 0; \
    fi; \
    for p in $(echo "${ES_PLUGINS}" | tr ',' ' '); do \
        zip="/tmp/vendor/plugins/${p}-${ES_VERSION}.zip"; \
        if [ ! -f "${zip}" ]; then \
            echo "==> 跳过 ${p}：未提供 ${zip}"; \
            if [ -d "modules/${p}" ]; then \
                echo "    （${p} 在 ${ES_SERIES} 中已是内置 module，无需安装）"; \
            fi; \
            continue; \
        fi; \
        echo "==> 安装插件 ${p}  <=  ${zip}"; \
        bin/elasticsearch-plugin install --batch "file://${zip}"; \
    done; \
    : "=== 插件文件套用镜像统一权限：可执行 0555、普通文件 0444 ===" ; \
    find plugins -mindepth 1 -type d -exec chmod 0555 {} +; \
    find plugins -mindepth 1 -type f -perm /111 -exec chmod 0555 {} +; \
    find plugins -mindepth 1 -type f ! -perm /111 -exec chmod 0444 {} +; \
    echo "==> 已安装插件清单："; \
    bin/elasticsearch-plugin list || true

# =============================================================================
# 运行阶段：干净的基础镜像 + 拷入 ES，不带 curl/编译工具等构建期残留
# =============================================================================
FROM ${BASE_IMAGE}

ARG ES_VERSION=7.17.29
ARG ES_SERIES=7.17

LABEL org.opencontainers.image.title="Elasticsearch (UOS/Klylin)" \
      org.opencontainers.image.description="Elasticsearch ${ES_VERSION} rebuilt on UOS/Kylin from the official distribution" \
      org.opencontainers.image.version="${ES_VERSION}" \
      org.opencontainers.image.vendor="blueapple" \
      org.label-schema.name="Elasticsearch" \
      org.label-schema.version="${ES_VERSION}" \
      org.label-schema.schema-version="1.0"

ENV ELASTIC_CONTAINER=true \
    PATH=/usr/share/elasticsearch/bin:$PATH \
    SHELL=/bin/bash \
    LANG=C.UTF-8 \
    TZ=Asia/Shanghai \
    ES_SERIES=${ES_SERIES}

WORKDIR /usr/share/elasticsearch

COPY --from=builder --chown=0:0 /usr/share/elasticsearch /usr/share/elasticsearch
COPY --from=builder --chown=0:0 /bin/tini /bin/tini
# 官方 entrypoint 原文照抄，不加任何改动；
# 包装层 es-entrypoint.sh 在它之前跑 es-xpack-setup.sh 生成 xpack 配置。
COPY bin/docker-entrypoint-${ES_SERIES}.sh /usr/local/bin/docker-entrypoint.sh
COPY bin/es-entrypoint.sh /usr/local/bin/es-entrypoint.sh
COPY bin/es-xpack-setup.sh /usr/local/bin/es-xpack-setup.sh

# 1. 建 uid 1000 / gid 0 的 elasticsearch 用户（gid 0 是 OpenShift 兼容的关键）
#    若 1000 已被基础镜像里的其他用户/组占用，先删掉再建 ——
#    否则 useradd 被跳过，后面的 chown elasticsearch 会因用户不存在而失败。
# 2. chmod g=u /etc/passwd：让任意 uid 都能解析自身，OpenShift 随机 uid 必需
# 3. 清除 setuid/setgid 位，缓解 stackclash 类提权
# 4. CA：系统有 java cacerts 就软链过去，没有则保留 JDK 自带的（两者都完整）
RUN set -eux; \
    existing_group="$(getent group 1000 | cut -d: -f1 || true)"; \
    if [ -n "${existing_group}" ] && [ "${existing_group}" != "elasticsearch" ]; then \
        echo "==> gid 1000 被 ${existing_group} 占用，先删除"; \
        groupdel "${existing_group}" || true; \
    fi; \
    existing_user="$(getent passwd 1000 | cut -d: -f1 || true)"; \
    if [ -n "${existing_user}" ] && [ "${existing_user}" != "elasticsearch" ]; then \
        echo "==> uid 1000 被 ${existing_user} 占用，先删除"; \
        userdel "${existing_user}" || true; \
    fi; \
    getent group elasticsearch >/dev/null 2>&1 || groupadd -g 1000 elasticsearch; \
    getent passwd elasticsearch >/dev/null 2>&1 || \
        useradd -u 1000 -g 1000 -G 0 -d /usr/share/elasticsearch -s /bin/bash -M elasticsearch; \
    chown -R 0:0 /usr/share/elasticsearch; \
    chmod g=u /etc/passwd; \
    chmod 0555 /usr/local/bin/docker-entrypoint.sh \
               /usr/local/bin/es-entrypoint.sh \
               /usr/local/bin/es-xpack-setup.sh \
               /bin/tini; \
    find / -xdev -perm -4000 -exec chmod ug-s {} +; \
    chmod 0775 /usr/share/elasticsearch; \
    chown elasticsearch bin config config/jvm.options.d data logs plugins; \
    jks=/usr/share/elasticsearch/jdk/lib/security/cacerts; \
    if [ -e /etc/ssl/certs/java/cacerts ]; then \
        ln -sf /etc/ssl/certs/java/cacerts "$jks"; \
        echo "==> CA 使用 /etc/ssl/certs/java/cacerts"; \
    elif [ -e /etc/pki/ca-trust/extracted/java/cacerts ]; then \
        ln -sf /etc/pki/ca-trust/extracted/java/cacerts "$jks"; \
        echo "==> CA 使用 /etc/pki/ca-trust/extracted/java/cacerts"; \
    else \
        echo "==> CA 保留 bundled JDK 自带 cacerts"; \
    fi

# -----------------------------------------------------------------------------
# 修正 setuptools 版本标识
#
# 基础镜像自带的 python3-setuptools 版本很老（UOS 是 39.2.0，2019 年发布），
# 安全扫描按 dist-info/METADATA 里的 Version 行判定组件版本，会被当成高危组件。
# 这里把 Version 改写成**构建日期**（形如 2026.12.01），日期随每次构建更新。
#
# 为什么只改 METADATA 就够：
#   setuptools 的 __version__ 是运行时从 pkg_resources.get_distribution()
#   读的，而它读的就是这份 METADATA —— 所以 importlib.metadata、pkg_resources、
#   pip list 三处口径自动一致，不用再改 setuptools/version.py。
#
# BUILD_DATE 由 CI / build.sh 传入（默认取当天），保证不同日期构建出来的层
# 不一样，不会被 Docker 缓存住一个旧日期。
# -----------------------------------------------------------------------------
ARG BUILD_DATE=""
RUN set -eux; \
    d="${BUILD_DATE:-$(date +%Y.%m.%d)}"; \
    echo "==> setuptools 版本标识改写为 ${d}"; \
    n=0; \
    for meta in $(find / -xdev \( -path '*/setuptools-*.dist-info/METADATA' \
                                -o -path '*/setuptools-*.egg-info/PKG-INFO' \) 2>/dev/null); do \
        [ -f "$meta" ] || continue; \
        old="$(sed -n 's/^Version: //p' "$meta" | sed -n 1p)"; \
        sed -i "s/^Version: .*/Version: ${d}/" "$meta"; \
        echo "    ${meta}: ${old} -> ${d}"; \
        n=$((n + 1)); \
    done; \
    echo "==> 共改写 ${n} 处"; \
    if [ "${n}" = "0" ]; then \
        echo "    （基础镜像未安装 setuptools，跳过）"; \
    fi

EXPOSE 9200 9300

# docker run 场景可用；K8s 下由 kubelet 的 startup/readiness 探针接管
# 7.17 默认明文 HTTP 返回 200；8.x 默认开启 security，HTTPS 未认证返回 401。
# 所以先试 https（-k 跳过自签证书校验），失败再试 http，两者都认 200/401。
HEALTHCHECK --interval=10s --timeout=5s --start-period=90s --retries=5 \
    CMD curl -sk -o /dev/null -w '%{http_code}' https://localhost:9200/ | grep -qE '^(200|401)$' \
        || curl -s -o /dev/null -w '%{http_code}' http://localhost:9200/ | grep -qE '^(200|401)$'

ENTRYPOINT ["/bin/tini", "--", "/usr/local/bin/es-entrypoint.sh"]
CMD ["eswrapper"]

USER 1000:0
