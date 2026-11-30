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
#   REGISTRY        推送到该仓库，如 harbor.example.com:8443（默认不推）
#   NAMESPACE       仓库命名空间，默认 library
#   PUSH=1          构建完自动 push
#   NO_CACHE=1      禁用构建缓存
###############################################################################
set -euo pipefail

cd "$(dirname "$0")"

REGISTRY="${REGISTRY:-}"
NAMESPACE="${NAMESPACE:-library}"
PUSH="${PUSH:-0}"
NO_CACHE="${NO_CACHE:-0}"

DOCKER_BUILD_ARGS=()
[ "$NO_CACHE" = "1" ] && DOCKER_BUILD_ARGS+=(--no-cache)

log() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
ok()  { printf '\033[1;32m    %s\033[0m\n' "$*"; }
die() { printf '\033[1;31m!!! %s\033[0m\n' "$*" >&2; exit 1; }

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

maybe_push() {
  local img="$1"
  if [ "$PUSH" = "1" ] && [ -n "$REGISTRY" ]; then
    log "push ${img}"
    docker push "$img"
  fi
}

build_base() {
  local variant="$1"
  local img
  img="$(tag_of es-base "$variant")"
  log "构建基础层 ${variant} -> ${img}"
  docker build "${DOCKER_BUILD_ARGS[@]}" \
    -f "${BASE_FILE[$variant]}" \
    -t "$img" \
    .
  ok "$img"
  maybe_push "$img"
}

build_es() {
  local series="$1" variant="$2"
  local version="${ES_VERSION[$series]}"
  local base_img es_img
  base_img="$(tag_of es-base "$variant")"
  es_img="$(tag_of elasticsearch "${version}-${variant}")"

  log "构建 Elasticsearch ${version} @ ${variant}"
  docker build "${DOCKER_BUILD_ARGS[@]}" \
    -f dockerfiles/es.Dockerfile \
    --build-arg "BASE_IMAGE=${base_img}" \
    --build-arg "ES_SERIES=${series}" \
    --build-arg "ES_VERSION=${version}" \
    -t "$es_img" \
    .
  ok "$es_img"
  maybe_push "$es_img"
}

target="${1:-all}"
case "$target" in
  base)
    for v in "${VARIANTS[@]}"; do build_base "$v"; done
    ;;
  all)
    for v in "${VARIANTS[@]}"; do build_base "$v"; done
    # 系列列表从 versions.env 推导，新增系列不用改这里
    for s in $(printf '%s\n' "${!ES_VERSION[@]}" | sort -V); do
      for v in "${VARIANTS[@]}"; do build_es "$s" "$v"; done
    done
    ;;
  *)
    # 任意系列名（只要 versions.env 里有）都走这条
    if [ -n "${ES_VERSION[$target]:-}" ]; then
      for v in "${VARIANTS[@]}"; do
        build_base "$v"
        build_es "$target" "$v"
      done
    else
      die "未知目标: $target（可选 base / $(printf '%s / ' $(printf '%s\n' "${!ES_VERSION[@]}" | sort -V))all）"
    fi
    ;;
esac

log "完成"
docker images | grep -E 'es-base|elasticsearch' | head -20 || true
