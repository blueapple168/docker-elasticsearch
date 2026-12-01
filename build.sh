#!/usr/bin/env bash
###############################################################################
# 一键构建 Elasticsearch 信创镜像
#
# 基础镜像与 redis 仓库完全一致：
#   uos   -> ghcr.io/blueapple168/uos-server-20-1070a:latest   (yum, glibc 2.28)
#   kylin -> cr.kylinos.cn/kylin/kylin-server-minimal:v11-2503 (dnf5, glibc 2.38)
#
# 用法：
#   ./build.sh base        # 只构建两个基础层
#   ./build.sh 7.17        # 7.17.29 × (uos + kylin)
#   ./build.sh 8.19        # 8.19.26 × (uos + kylin)
#   ./build.sh 9.5         # 9.5.7   × (uos + kylin)
#   ./build.sh all         # 全量（2 个 base + 6 个 ES 镜像）
#
# 版本号统一在 versions.env 里改（GitHub Actions 读的是同一份文件）。
#
# 可选环境变量：
#   ARCH            amd64 / arm64 / both，默认 = 宿主架构（不加 --platform、tag 不带后缀）
#                   显式指定时 tag 加 -<arch> 后缀，与 CI 的 <tag>-<arch> 命名一致
#   REGISTRY        推送到该仓库，如 harbor.example.com:8443（默认不推）
#   NAMESPACE       仓库命名空间，默认 library
#   PUSH=1          构建完自动 push
#   NO_CACHE=1      禁用构建缓存
#   JDK_TARBALL     手动指定 vendor/ 下的 JDK 包名
#                   （默认按系列自动挑：7.17 -> Temurin 21，8.19/9.5 -> Temurin 25）
#   BUILD_DATE      写进镜像 setuptools Version 标识的日期，默认当天（YYYY.MM.DD）
#   PLUGINS         要安装的插件，逗号分隔；默认 analysis-ik,repository-s3
#                   设为空（PLUGINS= ./build.sh all）即不装插件，与官方镜像一致
###############################################################################
set -euo pipefail

cd "$(dirname "$0")"

REGISTRY="${REGISTRY:-}"
NAMESPACE="${NAMESPACE:-library}"
PUSH="${PUSH:-0}"
NO_CACHE="${NO_CACHE:-0}"
ARCH_IN="${ARCH:-}"
JDK_TARBALL_IN="${JDK_TARBALL:-}"
# 构建日期：写进镜像里 setuptools 的 Version 标识，也参与层缓存键。
# 默认取当天，可用 BUILD_DATE=2026.12.01 覆盖（复现某次构建时用）。
BUILD_DATE="${BUILD_DATE:-$(date +%Y.%m.%d)}"
# 用 = 而不是 :-：显式传 PLUGINS= 空串时保持为空（关闭插件安装）
: "${PLUGINS=analysis-ik,repository-s3}"

DOCKER_BUILD_ARGS=()
[ "$NO_CACHE" = "1" ] && DOCKER_BUILD_ARGS+=(--no-cache)

log() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
ok()  { printf '\033[1;32m    %s\033[0m\n' "$*"; }
die() { printf '\033[1;31m!!! %s\033[0m\n' "$*" >&2; exit 1; }

# ---- 宿主架构 ----
case "$(uname -m)" in
  x86_64|amd64)  HOST_ARCH=amd64 ;;
  aarch64|arm64) HOST_ARCH=arm64 ;;
  *)             HOST_ARCH="$(uname -m)" ;;
esac

# 显式指定 ARCH 才做多架构 / 跨架构；否则沿用宿主架构，tag 不带后缀（向后兼容）
case "$ARCH_IN" in
  "")            ARCH_LIST="$HOST_ARCH"; ARCH_SUFFIX=0 ;;
  both)          ARCH_LIST="amd64 arm64"; ARCH_SUFFIX=1 ;;
  amd64|arm64)   ARCH_LIST="$ARCH_IN";   ARCH_SUFFIX=1 ;;
  *) die "ARCH 只接受 amd64 / arm64 / both，收到: $ARCH_IN" ;;
esac

# 架构 -> Temurin 包名里的架构标识
jdk_arch_of() {
  case "$1" in
    arm64) echo aarch64 ;;
    *)     echo x64 ;;
  esac
}

# ES 版本表：系列 -> 版本。唯一来源是 versions.env（GitHub Actions 也读同一份）
[ -f versions.env ] || { echo "ERROR: 缺少 versions.env" >&2; exit 1; }
declare -A ES_VERSION=()
while IFS='=' read -r _k _v; do
  _k="${_k//[[:space:]]/}"; _v="${_v//[[:space:]]/}"
  [ -z "$_k" ] && continue
  case "$_k" in \#*) continue ;; esac
  ES_VERSION["$_k"]="$_v"
done < versions.env
unset _k _v

# 基础层：变体 -> Dockerfile
declare -A BASE_FILE=(
  ["uos"]="dockerfiles/base/uos.Dockerfile"
  ["kylin"]="dockerfiles/base/kylin.Dockerfile"
)

VARIANTS=(uos kylin)

tag_of() {
  local name="$1" tag="$2"
  if [ -n "$REGISTRY" ]; then
    echo "${REGISTRY}/${NAMESPACE}/${name}:${tag}"
  else
    echo "${name}:${tag}"
  fi
}

# 显式 ARCH 时给 tag 加 -<arch>，与 CI 的 <tag>-<arch> 对齐
suffixed() {
  if [ "$ARCH_SUFFIX" = "1" ]; then echo "$1-$2"; else echo "$1"; fi
}

maybe_push() {
  local img="$1"
  if [ "$PUSH" = "1" ] && [ -n "$REGISTRY" ]; then
    log "push ${img}"
    docker push "$img"
  fi
}

# JDK 版本按系列定，两个变体（UOS / 麒麟）都替换 bundled JDK：
#   7.17     -> Temurin 21（7.17 支持的上限）
#   8.19/9.5 -> Temurin 25
# 为什么 8.19 不能用 21：ES 8.16+ 的 entitlement 是多版本 jar、按 JDK 版本插桩，
# 8.19.26 在 JDK 21 上启动即崩（NotEntitledException: CalendarDataProvider.<init>()），
# 而同一个 21 在 9.5.7 上完全正常 —— 所以只能按系列分别定版本。
jdk_major_of() {
  case "$1" in
    7.17) echo 21 ;;
    *)    echo 25 ;;
  esac
}

pick_jdk() {
  local series="$1" variant="$2" arch="$3"
  if [ -n "$JDK_TARBALL_IN" ]; then echo "$JDK_TARBALL_IN"; return; fi
  local major ja cand
  major="$(jdk_major_of "$series")"
  ja="$(jdk_arch_of "$arch")"
  # 不用 ls | head -1：脚本开了 pipefail，head 提前退出会让 ls 收到 SIGPIPE 把整脚本带崩
  cand=(vendor/OpenJDK"${major}"U-jdk_"${ja}"_linux_hotspot*.tar.gz)
  if [ -e "${cand[0]}" ]; then
    echo "${cand[0]}"
  else
    # 回退到镜像自带 JDK：8.19/9.5 在 UOS(glibc 2.28) 上会直接起不来，必须醒目提醒
    printf '\033[1;33m    [warn] vendor/ 下没有 OpenJDK%sU-jdk_%s_*，%s/%s 将使用镜像自带 JDK\n\033[0m' \
      "$major" "$ja" "$series" "$variant" >&2
    echo ""
  fi
}

# 插件包预下载到 vendor/plugins/，Dockerfile 只从本地文件安装（内网可复现）。
# repository-s3 只有 7.17 需要：8.19/9.5 已把它内置成 modules/repository-s3，
# 官方在 artifacts.elastic.co 上不再发布这两个系列的独立 zip（实测 404）。
prepare_plugins() {
  local series="$1" version="$2"
  [ -n "$PLUGINS" ] || return 0
  mkdir -p vendor/plugins

  local ik="vendor/plugins/analysis-ik-${version}.zip"
  if [ -f "$ik" ]; then
    ok "复用已下载的 IK 包 $(basename "$ik")"
  else
    log "下载 IK ${version}"
    curl -fSL --http1.1 --retry 10 --retry-delay 5 --retry-all-errors \
         --connect-timeout 20 -o "$ik" \
         "https://release.infinilabs.com/analysis-ik/stable/elasticsearch-analysis-ik-${version}.zip"
  fi

  if [ "$series" = "7.17" ]; then
    local s3="vendor/plugins/repository-s3-${version}.zip"
    if [ -f "$s3" ]; then
      ok "复用已下载的 repository-s3 包 $(basename "$s3")"
    else
      log "下载 repository-s3 ${version}"
      curl -fSL --http1.1 --retry 10 --retry-delay 5 --retry-all-errors \
           --connect-timeout 20 -o "$s3" \
           "https://artifacts.elastic.co/downloads/elasticsearch-plugins/repository-s3/repository-s3-${version}.zip"
    fi
  fi
}

build_base() {
  local variant="$1" arch="$2"
  local img platform=()
  img="$(tag_of es-base "$(suffixed "$variant" "$arch")")"
  [ "$ARCH_SUFFIX" = "1" ] && platform=(--platform "linux/$arch")
  log "构建基础层 ${variant}/${arch} -> ${img}"
  docker build "${DOCKER_BUILD_ARGS[@]}" "${platform[@]}" \
    -f "${BASE_FILE[$variant]}" \
    -t "$img" \
    .
  ok "$img"
  maybe_push "$img"
}

build_es() {
  local series="$1" variant="$2" arch="$3"
  local version="${ES_VERSION[$series]}"
  local base_img es_img jdk platform=()
  base_img="$(tag_of es-base "$(suffixed "$variant" "$arch")")"
  es_img="$(tag_of elasticsearch "$(suffixed "${version}-${variant}" "$arch")")"
  jdk="$(pick_jdk "$series" "$variant" "$arch")"
  [ "$ARCH_SUFFIX" = "1" ] && platform=(--platform "linux/$arch")

  prepare_plugins "$series" "$version"

  log "构建 Elasticsearch ${version} @ ${variant}/${arch}"
  local extra=()
  if [ -n "$jdk" ]; then
    [ -f "$jdk" ] || die "找不到 JDK 包: $jdk"
    log "替换 bundled JDK -> $(basename "$jdk")"
    extra+=(--build-arg "JDK_TARBALL=$(basename "$jdk")")
  fi
  if [ -n "$PLUGINS" ]; then
    log "安装插件 -> ${PLUGINS}"
    extra+=(--build-arg "ES_PLUGINS=${PLUGINS}")
  fi

  docker build "${DOCKER_BUILD_ARGS[@]}" "${platform[@]}" \
    -f dockerfiles/es.Dockerfile \
    --build-arg "BASE_IMAGE=${base_img}" \
    --build-arg "ES_SERIES=${series}" \
    --build-arg "ES_VERSION=${version}" \
    --build-arg "BUILD_DATE=${BUILD_DATE}" \
    "${extra[@]}" \
    -t "$es_img" \
    .
  ok "$es_img"
  maybe_push "$es_img"
}

build_all_for_series() {
  local series="$1"
  for a in $ARCH_LIST; do
    for v in "${VARIANTS[@]}"; do
      build_base "$v" "$a"
      build_es "$series" "$v" "$a"
    done
  done
}

target="${1:-all}"
case "$target" in
  base)
    for a in $ARCH_LIST; do
      for v in "${VARIANTS[@]}"; do build_base "$v" "$a"; done
    done
    ;;
  all)
    for a in $ARCH_LIST; do
      for v in "${VARIANTS[@]}"; do build_base "$v" "$a"; done
    done
    # 系列列表从 versions.env 推导，新增系列不用改这里
    for s in $(printf '%s\n' "${!ES_VERSION[@]}" | sort -V); do
      for a in $ARCH_LIST; do
        for v in "${VARIANTS[@]}"; do build_es "$s" "$v" "$a"; done
      done
    done
    ;;
  *)
    # 任意系列名（只要 versions.env 里有）都走这条
    if [ -n "${ES_VERSION[$target]:-}" ]; then
      build_all_for_series "$target"
    else
      die "未知目标: $target（可选 base / $(printf '%s / ' $(printf '%s\n' "${!ES_VERSION[@]}" | sort -V))all）"
    fi
    ;;
esac

log "完成"
docker images --format '{{.Repository}}:{{.Tag}}' | grep -E 'es-base|elasticsearch' || true

if [ "$ARCH_IN" = "both" ] && [ "$PUSH" = "1" ] && [ -n "$REGISTRY" ]; then
  cat <<EOF

提示：两个架构已分别推送为 <tag>-amd64 / <tag>-arm64。要合成单 tag 多架构：
  docker buildx imagetools create -t ${REGISTRY}/${NAMESPACE}/elasticsearch:<version>-<variant> \\
    ${REGISTRY}/${NAMESPACE}/elasticsearch:<version>-<variant>-amd64 \\
    ${REGISTRY}/${NAMESPACE}/elasticsearch:<version>-<variant>-arm64
EOF
fi
