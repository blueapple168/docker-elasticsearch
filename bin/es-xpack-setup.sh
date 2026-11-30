#!/bin/bash
###############################################################################
# es-xpack-setup.sh —— 容器启动时按环境变量生成 xpack 安全配置
#
# 设计原则：
#   1. 所有变量都是可选的。一个都不设时，本脚本对镜像行为零影响。
#   2. 非敏感设置写进 elasticsearch.yml 的「受管块」，每次启动整块重写，
#      所以重复重启不会堆叠出重复配置，环境变量撤掉后旧配置也会被清掉。
#   3. 口令类（私钥口令、keystore 口令）一律进 ES keystore，不落 yml、
#      不出现在命令行和 ps 里。
#   4. 证书文件只读，由使用者挂载进来（默认建议挂到
#      /usr/share/elasticsearch/config/certs），镜像里不放任何证书。
#
# 官方 docker-entrypoint.sh 一行未改，本脚本由 es-entrypoint.sh 在其之前调用。
###############################################################################
set -euo pipefail

ES_HOME="${ES_HOME:-/usr/share/elasticsearch}"
ES_PATH_CONF="${ES_PATH_CONF:-$ES_HOME/config}"
YML="$ES_PATH_CONF/elasticsearch.yml"
KEYSTORE_BIN="$ES_HOME/bin/elasticsearch-keystore"
ES_SERIES="${ES_SERIES:-8.19}"

MARK_BEGIN='# >>> es-xpack-setup 受管块（每次启动自动重写，请勿手工编辑） >>>'
MARK_END='# <<< es-xpack-setup 受管块 <<<'

log() { printf '\033[1;36m[es-xpack]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[es-xpack] WARN\033[0m %s\n' "$*" >&2; }
die() { printf '\033[1;31m[es-xpack] ERROR\033[0m %s\n' "$*" >&2; exit 1; }

# true / 1 / yes / on -> true，其余视为 false；非法值直接报错
as_bool() {
    case "$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')" in
        true|1|yes|on)   echo true ;;
        false|0|no|off)  echo false ;;
        *) return 1 ;;
    esac
}

SETTINGS=()
SECRETS=()   # 形如 "keystore.key=value"

add() { SETTINGS+=("$1: $2"); }
add_list() {
    local out="[" ; local first=1
    for v in "${@:2}"; do
        [ -z "$v" ] && continue
        [ "$first" = 1 ] || out+=", "
        out+="\"$v\""; first=0
    done
    out+="]"
    SETTINGS+=("$1: $out")
}
add_secret() { SECRETS+=("$1=$2"); }

# 证书文件必须存在，否则早点失败，别等 ES 起来才报看不懂的错
require_file() {
    local desc="$1" path="$2"
    [ -n "$path" ] || die "$desc 路径为空"
    [ -r "$path" ] || die "$desc 不存在或不可读: $path（确认已挂载进容器）"
}

###############################################################################
# 1. security 总开关
###############################################################################
if [ -n "${XPACK_SECURITY_ENABLED:-}" ]; then
    v="$(as_bool "$XPACK_SECURITY_ENABLED")" || die "XPACK_SECURITY_ENABLED 只接受 true/false，收到: $XPACK_SECURITY_ENABLED"
    add "xpack.security.enabled" "$v"
    log "xpack.security.enabled = $v"
fi

###############################################################################
# 2. HTTP 层 TLS（对外提供 HTTPS）
###############################################################################
TLS_TOUCHED=0

if [ -n "${ES_HTTP_SSL_ENABLED:-}" ]; then
    v="$(as_bool "$ES_HTTP_SSL_ENABLED")" || die "ES_HTTP_SSL_ENABLED 只接受 true/false，收到: $ES_HTTP_SSL_ENABLED"
    if [ "$v" = "false" ]; then
        add "xpack.security.http.ssl.enabled" "false"
        log "xpack.security.http.ssl.enabled = false"
    fi
fi

if [ -n "${ES_HTTP_SSL_KEYSTORE:-}" ]; then
    # PKCS#12 / JKS 形式
    require_file "ES_HTTP_SSL_KEYSTORE" "$ES_HTTP_SSL_KEYSTORE"
    add "xpack.security.http.ssl.enabled" "true"
    add "xpack.security.http.ssl.keystore.path" "$ES_HTTP_SSL_KEYSTORE"
    if [ -n "${ES_HTTP_SSL_KEYSTORE_PASSWORD:-}" ]; then
        add_secret "xpack.security.http.ssl.keystore.secure_password" "$ES_HTTP_SSL_KEYSTORE_PASSWORD"
    fi
    TLS_TOUCHED=1
    log "HTTP TLS: keystore 模式 -> $ES_HTTP_SSL_KEYSTORE"
elif [ -n "${ES_HTTP_SSL_CERT:-}" ] || [ -n "${ES_HTTP_SSL_KEY:-}" ]; then
    # PEM 形式
    require_file "ES_HTTP_SSL_CERT" "${ES_HTTP_SSL_CERT:-}"
    require_file "ES_HTTP_SSL_KEY" "${ES_HTTP_SSL_KEY:-}"
    add "xpack.security.http.ssl.enabled" "true"
    add "xpack.security.http.ssl.certificate" "$ES_HTTP_SSL_CERT"
    add "xpack.security.http.ssl.key" "$ES_HTTP_SSL_KEY"
    if [ -n "${ES_HTTP_SSL_KEY_PASSWORD:-}" ]; then
        add_secret "xpack.security.http.ssl.secure_key_passphrase" "$ES_HTTP_SSL_KEY_PASSWORD"
    fi
    TLS_TOUCHED=1
    log "HTTP TLS: PEM 模式 cert=$ES_HTTP_SSL_CERT"
fi

if [ -n "${ES_HTTP_SSL_CA:-}" ]; then
    require_file "ES_HTTP_SSL_CA" "$ES_HTTP_SSL_CA"
    add_list "xpack.security.http.ssl.certificate_authorities" "$ES_HTTP_SSL_CA"
    if [ -n "${ES_HTTP_SSL_CLIENT_AUTH:-}" ]; then
        add "xpack.security.http.ssl.client_authentication" "$ES_HTTP_SSL_CLIENT_AUTH"
    fi
    TLS_TOUCHED=1
    log "HTTP TLS: 客户端 CA=$ES_HTTP_SSL_CA"
fi

###############################################################################
# 3. transport 层 TLS（节点之间通信，集群必需）
###############################################################################
if [ -n "${ES_TRANSPORT_SSL_ENABLED:-}" ]; then
    v="$(as_bool "$ES_TRANSPORT_SSL_ENABLED")" || die "ES_TRANSPORT_SSL_ENABLED 只接受 true/false，收到: $ES_TRANSPORT_SSL_ENABLED"
    if [ "$v" = "false" ]; then
        add "xpack.security.transport.ssl.enabled" "false"
        log "xpack.security.transport.ssl.enabled = false"
    fi
fi

if [ -n "${ES_TRANSPORT_SSL_KEYSTORE:-}" ]; then
    require_file "ES_TRANSPORT_SSL_KEYSTORE" "$ES_TRANSPORT_SSL_KEYSTORE"
    add "xpack.security.transport.ssl.enabled" "true"
    add "xpack.security.transport.ssl.keystore.path" "$ES_TRANSPORT_SSL_KEYSTORE"
    if [ -n "${ES_TRANSPORT_SSL_KEYSTORE_PASSWORD:-}" ]; then
        add_secret "xpack.security.transport.ssl.keystore.secure_password" "$ES_TRANSPORT_SSL_KEYSTORE_PASSWORD"
    fi
    TLS_TOUCHED=1
    log "transport TLS: keystore 模式 -> $ES_TRANSPORT_SSL_KEYSTORE"
elif [ -n "${ES_TRANSPORT_SSL_CERT:-}" ] || [ -n "${ES_TRANSPORT_SSL_KEY:-}" ]; then
    require_file "ES_TRANSPORT_SSL_CERT" "${ES_TRANSPORT_SSL_CERT:-}"
    require_file "ES_TRANSPORT_SSL_KEY" "${ES_TRANSPORT_SSL_KEY:-}"
    add "xpack.security.transport.ssl.enabled" "true"
    add "xpack.security.transport.ssl.certificate" "$ES_TRANSPORT_SSL_CERT"
    add "xpack.security.transport.ssl.key" "$ES_TRANSPORT_SSL_KEY"
    if [ -n "${ES_TRANSPORT_SSL_KEY_PASSWORD:-}" ]; then
        add_secret "xpack.security.transport.ssl.secure_key_passphrase" "$ES_TRANSPORT_SSL_KEY_PASSWORD"
    fi
    TLS_TOUCHED=1
    log "transport TLS: PEM 模式 cert=$ES_TRANSPORT_SSL_CERT"
fi

if [ -n "${ES_TRANSPORT_SSL_CA:-}" ]; then
    require_file "ES_TRANSPORT_SSL_CA" "$ES_TRANSPORT_SSL_CA"
    add_list "xpack.security.transport.ssl.certificate_authorities" "$ES_TRANSPORT_SSL_CA"
    # 配了 CA 就默认校验对端证书；要放宽可用 ES_TRANSPORT_SSL_VERIFICATION_MODE 覆盖
    add "xpack.security.transport.ssl.verification_mode" "${ES_TRANSPORT_SSL_VERIFICATION_MODE:-certificate}"
    TLS_TOUCHED=1
    log "transport TLS: CA=$ES_TRANSPORT_SSL_CA verification_mode=${ES_TRANSPORT_SSL_VERIFICATION_MODE:-certificate}"
fi

###############################################################################
# 4. 8.x/9.x：关掉自动 TLS 配置
#    只要我们自己给了证书，就不能再让 ES 去生成自签证书覆盖掉。
#    7.17 没有这个设置项，写进去会因为「未知配置」直接启动失败，所以按系列区分。
###############################################################################
if [ "$TLS_TOUCHED" = "1" ]; then
    case "$ES_SERIES" in
        8.*|9.*) add "xpack.security.autoconfiguration.enabled" "false" ;;
    esac
fi

###############################################################################
# 5. 重写 elasticsearch.yml 的受管块
###############################################################################
[ -f "$YML" ] || die "找不到 $YML，ES_PATH_CONF 是否设置正确？"

# 先摘掉上一次留下的受管块（幂等）
if grep -qF "$MARK_BEGIN" "$YML"; then
    awk -v b="$MARK_BEGIN" -v e="$MARK_END" '
        $0 == b { skip = 1; next }
        $0 == e { skip = 0; next }
        !skip   { print }
    ' "$YML" > "$YML.es-xpack.tmp"
    mv "$YML.es-xpack.tmp" "$YML"
    log "已清理上一次的受管块"
fi

if [ "${#SETTINGS[@]}" -eq 0 ]; then
    log "未提供任何 xpack 相关环境变量，配置保持原样"
else
    {
        printf '\n%s\n' "$MARK_BEGIN"
        for line in "${SETTINGS[@]}"; do
            printf '%s\n' "$line"
        done
        printf '%s\n' "$MARK_END"
    } >> "$YML"
    log "已写入 ${#SETTINGS[@]} 条设置到 $YML"
fi

###############################################################################
# 6. 口令写进 keystore（-f 覆盖旧值，避免重启时卡在交互确认）
###############################################################################
if [ "${#SECRETS[@]}" -gt 0 ]; then
    [ -x "$KEYSTORE_BIN" ] || die "找不到 $KEYSTORE_BIN"
    if [ ! -f "$ES_PATH_CONF/elasticsearch.keystore" ]; then
        "$KEYSTORE_BIN" create >/dev/null
        log "已创建 elasticsearch.keystore"
    fi
    for kv in "${SECRETS[@]}"; do
        k="${kv%%=*}"; v="${kv#*=}"
        printf '%s' "$v" | "$KEYSTORE_BIN" add -f -x "$k" >/dev/null
        log "keystore 已写入 $k"
    done
    unset v kv k
fi

# root 启动时（少见）把生成的文件交回给运行用户，否则下次以 1000 启动写不进去
if [ "$(id -u)" = "0" ] && id -u elasticsearch >/dev/null 2>&1; then
    chown 1000:0 "$YML" 2>/dev/null || true
    [ -f "$ES_PATH_CONF/elasticsearch.keystore" ] && chown 1000:0 "$ES_PATH_CONF/elasticsearch.keystore" 2>/dev/null || true
fi

log "完成"
