#!/bin/bash
###############################################################################
# es-entrypoint.sh —— 容器入口包装
#
# 只做一件事：在官方 docker-entrypoint.sh 之前跑一遍 es-xpack-setup.sh，
# 把环境变量翻译成 elasticsearch.yml 设置和 keystore 口令。
#
# 官方 entrypoint 保持原文未改（bin/docker-entrypoint-<系列>.sh 原样 COPY），
# 这样将来跟上游对齐时只需要替换那三个文件，本包装层不受影响。
###############################################################################
set -e

# 与官方 entrypoint 的判断保持一致：
#   CMD 默认是 eswrapper，或者用户显式指定 bin/elasticsearch
# 其他命令（比如 docker run --rm img bash）直接放行，不碰配置，
# 免得调试用的临时容器因为环境变量不合法而起不来。
case "${1:-}" in
    eswrapper|*elasticsearch*)
        /usr/local/bin/es-xpack-setup.sh
        ;;
esac

exec /usr/local/bin/docker-entrypoint.sh "$@"
