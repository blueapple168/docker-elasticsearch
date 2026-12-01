{{/* ---------------------------------------------------------------------------
  名称与标签
--------------------------------------------------------------------------- */}}
{{- define "es.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "es.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := default .Chart.Name .Values.nameOverride -}}
{{- if contains $name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "es.headlessName" -}}
{{- printf "%s-headless" (include "es.fullname" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "es.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "es.selectorLabels" -}}
app.kubernetes.io/name: {{ include "es.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "es.labels" -}}
helm.sh/chart: {{ include "es.chart" . }}
{{ include "es.selectorLabels" . }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{/* ---------------------------------------------------------------------------
  部署模式
  isCluster  → "true" / ""（空串，便于直接当布尔用）
  architecture 只接受 cluster / standalone，schema 里已做枚举校验；
  这里对未知值一律按 cluster 处理，避免拼错时静默降级成单机。
--------------------------------------------------------------------------- */}}
{{- define "es.isCluster" -}}
{{- if eq (toString .Values.architecture) "standalone" -}}{{- else -}}true{{- end -}}
{{- end -}}

{{/* 实际副本数：集群模式 = cluster.nodes，单机模式 = 1 */}}
{{- define "es.replicas" -}}
{{- if include "es.isCluster" . -}}
{{- int .Values.cluster.nodes -}}
{{- else -}}
1
{{- end -}}
{{- end -}}

{{/* 对外访问地址（给 NOTES 用） */}}
{{- define "es.serviceName" -}}
{{- if include "es.isCluster" . -}}
{{- include "es.headlessName" . -}}
{{- else -}}
{{- include "es.fullname" . -}}
{{- end -}}
{{- end -}}

{{/* ---------------------------------------------------------------------------
  镜像地址：registry 为空时不留前导斜杠
--------------------------------------------------------------------------- */}}
{{- define "es.image" -}}
{{- if .Values.image.registry -}}
{{- printf "%s/%s:%s" .Values.image.registry .Values.image.repository .Values.image.tag -}}
{{- else -}}
{{- printf "%s:%s" .Values.image.repository .Values.image.tag -}}
{{- end -}}
{{- end -}}

{{/* ---------------------------------------------------------------------------
  ServiceAccount 名称
--------------------------------------------------------------------------- */}}
{{- define "es.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
{{- default (include "es.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
{{- default "default" .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{/* ---------------------------------------------------------------------------
  K8s / JVM 数量字符串 → MiB 整数

  三种单位语义必须区分，不能统一转小写：
    Ki / Mi / Gi / Ti   1024 进制（K8s 的 limits.memory）
    K  / M  / G  / T    1000 进制（K8s 也允许这么写，但语义是 1000）
    k  / m  / g  / t    1024 进制（ES 的 jvm.options，-Xmx2g = 2048m）
    纯数字               字节数
--------------------------------------------------------------------------- */}}
{{- define "es.toMiB" -}}
{{- $q := . | toString | trim -}}
{{- $n := regexFind "[0-9]+(\\.[0-9]+)?" $q | float64 -}}
{{- $u := regexFind "[A-Za-z]+$" $q -}}
{{- $mib := 0.0 -}}
{{- if or (eq $u "Ki") (eq $u "Mi") (eq $u "Gi") (eq $u "Ti") -}}
  {{- if eq $u "Ki" -}}{{- $mib = divf $n 1024.0 -}}
  {{- else if eq $u "Mi" -}}{{- $mib = $n -}}
  {{- else if eq $u "Gi" -}}{{- $mib = mulf $n 1024.0 -}}
  {{- else -}}{{- $mib = mulf $n 1048576.0 -}}{{- end -}}
{{- else if or (eq $u "K") (eq $u "M") (eq $u "G") (eq $u "T") -}}
  {{- if eq $u "K" -}}{{- $mib = divf (mulf $n 1000.0) 1048576.0 -}}
  {{- else if eq $u "M" -}}{{- $mib = divf (mulf $n 1000000.0) 1048576.0 -}}
  {{- else if eq $u "G" -}}{{- $mib = divf (mulf $n 1000000000.0) 1048576.0 -}}
  {{- else -}}{{- $mib = divf (mulf $n 1000000000000.0) 1048576.0 -}}{{- end -}}
{{- else if or (eq $u "k") (eq $u "m") (eq $u "g") (eq $u "t") -}}
  {{- if eq $u "k" -}}{{- $mib = divf $n 1024.0 -}}
  {{- else if eq $u "m" -}}{{- $mib = $n -}}
  {{- else if eq $u "g" -}}{{- $mib = mulf $n 1024.0 -}}
  {{- else -}}{{- $mib = mulf $n 1048576.0 -}}{{- end -}}
{{- else if eq $u "" -}}
  {{- $mib = divf $n 1048576.0 -}}
{{- else -}}
  {{- $mib = $n -}}
{{- end -}}
{{- $mib | floor | int -}}
{{- end -}}

{{/* ---------------------------------------------------------------------------
  最终 JVM 堆大小（MiB 整数）

  优先级：
    1. jvm.heap 显式给值（如 2g / 2048m）→ 原样解析
    2. 留空 → resources.limits.memory × heapRatio
    3. limits.memory 也没设 → 返回空串（不渲染 heap.options，交给 ES 自身 ergonomics）

  结果夹在 [512, maxHeap] 区间：
    - 下限 512MiB：低于这个值 ES 连基本模块都加载不起来
    - 上限 31744MiB：超过约 32GiB 后 compressed oops 失效，堆再大反而更慢
--------------------------------------------------------------------------- */}}
{{- define "es.heapMiB" -}}
{{- $raw := "" -}}
{{- if .Values.jvm.heap -}}
{{- $raw = .Values.jvm.heap | toString -}}
{{- else if .Values.resources.limits.memory -}}
{{- $lim := .Values.resources.limits.memory | toString -}}
{{- $limMib := include "es.toMiB" $lim | int -}}
{{- $ratio := .Values.jvm.heapRatio | default 0.5 | float64 -}}
{{- $raw = printf "%dm" (mulf $limMib $ratio | floor | int) -}}
{{- end -}}
{{- if $raw -}}
{{- $h := include "es.toMiB" $raw | int -}}
{{- $cap := include "es.toMiB" (.Values.jvm.maxHeap | default "31744m") | int -}}
{{- if gt $h $cap -}}{{- $h = $cap -}}{{- end -}}
{{- if lt $h 512 -}}{{- $h = 512 -}}{{- end -}}
{{- $h -}}
{{- end -}}
{{- end -}}

{{/* 给 NOTES 用：堆大小的来源说明 */}}
{{- define "es.heapDesc" -}}
{{- $h := include "es.heapMiB" . -}}
{{- if not $h -}}
未设置（无 limits.memory，交给 ES 自身 ergonomics）
{{- else if .Values.jvm.heap -}}
{{- printf "%s MiB（values 显式指定）" $h -}}
{{- else -}}
{{- printf "%s MiB（limits.memory %s × %.2f）" $h (toString .Values.resources.limits.memory) (.Values.jvm.heapRatio | default 0.5 | float64) -}}
{{- end -}}
{{- end -}}

{{/* ---------------------------------------------------------------------------
  密码 Secret 名称
--------------------------------------------------------------------------- */}}
{{- define "es.secretName" -}}
{{- if .Values.security.existingSecret -}}
{{- .Values.security.existingSecret -}}
{{- else -}}
{{- printf "%s-auth" (include "es.fullname" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{/* ---------------------------------------------------------------------------
  密码取值：优先 security.password；
  否则从已存在的 Secret 里读（helm upgrade 时保持密码不变）；
  都没有则随机生成（helm template 本地渲染时也会走到这里）。
--------------------------------------------------------------------------- */}}
{{- define "es.password" -}}
{{- $key := .Values.security.existingSecretPasswordKey -}}
{{- $pwd := .Values.security.password -}}
{{- if not $pwd -}}
{{- $existing := (lookup "v1" "Secret" .Release.Namespace (include "es.secretName" .)) -}}
{{- if and $existing (hasKey $existing.data $key) -}}
{{- $pwd = index $existing.data $key | b64dec -}}
{{- else -}}
{{- $pwd = randAlphaNum 24 -}}
{{- end -}}
{{- end -}}
{{- $pwd -}}
{{- end -}}

{{/* ---------------------------------------------------------------------------
  TLS 证书 Secret 名称
--------------------------------------------------------------------------- */}}
{{- define "es.tlsSecretName" -}}
{{- if .Values.tls.existingSecret -}}
{{- .Values.tls.existingSecret -}}
{{- else -}}
{{- printf "%s-tls" (include "es.fullname" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{/* 是否由 chart 签发证书 */}}
{{- define "es.tlsSelfSigned" -}}
{{- if and (not .Values.tls.existingSecret) .Values.tls.selfSigned.enabled -}}true{{- end -}}
{{- end -}}

{{/* TLS 是否被用到（任一通道开启） */}}
{{- define "es.tlsUsed" -}}
{{- if or .Values.tls.transport.enabled .Values.tls.http.enabled -}}true{{- end -}}
{{- end -}}

{{/* ---------------------------------------------------------------------------
  节点证书的 DNS SAN 列表（逗号分隔）

  覆盖三类名字：
    1. 每个 pod 的 FQDN / 短 FQDN / 短名 / pod 名
    2. Service 名（standalone 模式应用走 Service 访问，主机名校验要对得上）
    3. 用户追加的额外域名

  为什么要覆盖全部 pod：所有节点共用同一张证书，靠 SAN 覆盖所有身份，
  比「每节点一张证书 + 每节点一个 Secret」简单得多，滚动扩容时也不用补签。
--------------------------------------------------------------------------- */}}
{{- define "es.tlsDnsNames" -}}
{{- $sts := include "es.fullname" . -}}
{{- $hl := include "es.headlessName" . -}}
{{- $ns := .Release.Namespace -}}
{{- $nodes := int (include "es.replicas" .) -}}
{{- $dns := list "localhost" -}}
{{- $dns = append $dns (printf "%s.%s.svc.cluster.local" $sts $ns) -}}
{{- $dns = append $dns (printf "%s.%s.svc" $sts $ns) -}}
{{- $dns = append $dns $sts -}}
{{- $dns = append $dns (printf "%s.%s.svc.cluster.local" $hl $ns) -}}
{{- $dns = append $dns (printf "%s.%s.svc" $hl $ns) -}}
{{- $dns = append $dns $hl -}}
{{- range $i := until $nodes -}}
{{- $pod := printf "%s-%d" $sts $i -}}
{{- $dns = append $dns (printf "%s.%s.%s.svc.cluster.local" $pod $hl $ns) -}}
{{- $dns = append $dns (printf "%s.%s.%s.svc" $pod $hl $ns) -}}
{{- $dns = append $dns (printf "%s.%s" $pod $hl) -}}
{{- $dns = append $dns $pod -}}
{{- end -}}
{{- range $n := .Values.tls.selfSigned.extraDnsNames -}}
{{- $dns = append $dns (toString $n) -}}
{{- end -}}
{{- join "," (uniq $dns) -}}
{{- end -}}

{{/* 节点证书的 IP SAN 列表（逗号分隔） */}}
{{- define "es.tlsIpAddresses" -}}
{{- $ips := list "127.0.0.1" -}}
{{- range $ip := .Values.tls.selfSigned.extraIpAddresses -}}
{{- $ips = append $ips (toString $ip) -}}
{{- end -}}
{{- join "," (uniq $ips) -}}
{{- end -}}

{{/* ---------------------------------------------------------------------------
  TLS 证书内容

  返回 YAML（含 caCrt / caKey / nodeCrt / nodeKey 四个 base64 值），
  调用方用 `include ... | fromYaml` 取。

  复用逻辑：Secret 已存在且含 ca.crt / node.crt 时原样沿用，
  这样 helm upgrade 不会换证书 —— 换证书意味着集群内所有节点互相不信任，
  会直接分裂。要轮换证书请显式删掉 Secret 再 upgrade。

  注意：genCA / genSignedCert 每次调用都产生新的随机证书，
  所以本 helper 只能在一个模板文件里调用一次，多个文件各调一次会得到不同证书。
--------------------------------------------------------------------------- */}}
{{- define "es.tlsBundle" -}}
{{- $name := include "es.tlsSecretName" . -}}
{{- $existing := lookup "v1" "Secret" .Release.Namespace $name -}}
{{- if and $existing $existing.data (hasKey $existing.data "ca.crt") (hasKey $existing.data "node.crt") (hasKey $existing.data "node.key") -}}
caCrt: {{ index $existing.data "ca.crt" }}
caKey: {{ default "" (index $existing.data "ca.key") }}
nodeCrt: {{ index $existing.data "node.crt" }}
nodeKey: {{ index $existing.data "node.key" }}
{{- else -}}
{{- $days := int .Values.tls.selfSigned.validityDays -}}
{{- $ca := genCA (toString .Values.tls.selfSigned.caCommonName) $days -}}
{{- /* splitList 返回 []string，而 genSignedCert 要 []interface{}，
       必须用 list + append 重新构造，否则报 wrong type for value */ -}}
{{- $dns := list -}}
{{- range $n := splitList "," (include "es.tlsDnsNames" .) -}}
{{- $dns = append $dns $n -}}
{{- end -}}
{{- $ips := list -}}
{{- range $n := splitList "," (include "es.tlsIpAddresses" .) -}}
{{- $ips = append $ips $n -}}
{{- end -}}
{{- $cert := genSignedCert (toString .Values.tls.selfSigned.nodeCommonName) $ips $dns $days $ca -}}
caCrt: {{ $ca.Cert | b64enc }}
caKey: {{ $ca.Key | b64enc }}
nodeCrt: {{ $cert.Cert | b64enc }}
nodeKey: {{ $cert.Key | b64enc }}
{{- end -}}
{{- end -}}

{{/* ---------------------------------------------------------------------------
  StorageClass 自动探测

  取值优先级：
    1) persistence.storageClass 显式指定（"-" 表示 storageClassName: ""，即不指定）
    2) 集群里带 is-default-class=true 注解的 StorageClass
    3) 按 persistence.autoDetect.prefer 里的子串顺序，匹配第一个 StorageClass 名
    4) 名称排序后的第一个 StorageClass
    5) 都没有 → 空字符串（回落到集群默认行为）

  注意：helm template / --dry-run（无集群连接）时 lookup 返回空，
  此时只能走 1) 或回落到空字符串，属预期行为。
--------------------------------------------------------------------------- */}}
{{- define "es.storageClass" -}}
{{- $explicit := .Values.persistence.storageClass | default "" -}}
{{- if $explicit -}}
{{- $explicit -}}
{{- else if not .Values.persistence.autoDetect.enabled -}}
{{- "" -}}
{{- else -}}
{{- $list := lookup "storage.k8s.io/v1" "StorageClass" "" "" -}}
{{- $names := list -}}
{{- $default := "" -}}
{{- if and $list $list.items -}}
{{- range $sc := $list.items -}}
{{- $names = append $names $sc.metadata.name -}}
{{- $ann := default (dict) $sc.metadata.annotations -}}
{{- if eq (index $ann "storageclass.kubernetes.io/is-default-class" | default "") "true" -}}
{{- $default = $sc.metadata.name -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $picked := "" -}}
{{- if $default -}}
{{- $picked = $default -}}
{{- else if $names -}}
{{- $sorted := sortAlpha $names -}}
{{- range $pat := .Values.persistence.autoDetect.prefer -}}
{{- if not $picked -}}
{{- range $n := $sorted -}}
{{- if and (not $picked) (contains $pat $n) -}}
{{- $picked = $n -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if not $picked -}}
{{- $picked = first $sorted -}}
{{- end -}}
{{- end -}}
{{- $picked -}}
{{- end -}}
{{- end -}}

{{/* 给 NOTES 用：返回「实际选中的 SC + 来源说明」 */}}
{{- define "es.storageClassDesc" -}}
{{- $explicit := .Values.persistence.storageClass | default "" -}}
{{- $sc := include "es.storageClass" . -}}
{{- if eq $explicit "-" -}}
{{- "显式置空（storageClassName: \"\"）" -}}
{{- else if $explicit -}}
{{- printf "%s（values 显式指定）" $sc -}}
{{- else if $sc -}}
{{- printf "%s（自动探测）" $sc -}}
{{- else -}}
{{- "未指定（集群无 StorageClass 或 helm template 离线渲染）" -}}
{{- end -}}
{{- end -}}

{{/* ---------------------------------------------------------------------------
  镜像拉取凭证

  values.image.pullSecrets 显式给了就用；
  否则从 release 使用的 ServiceAccount 上继承（平台一般把 harbor 凭证挂在
  命名空间的 default SA 上，直接读出来复制到 Pod spec 与清理 Hook 的 SA 上）。
--------------------------------------------------------------------------- */}}
{{- define "es.pullSecrets" -}}
{{- if .Values.image.pullSecrets -}}
{{- toYaml .Values.image.pullSecrets -}}
{{- else -}}
{{- $sa := lookup "v1" "ServiceAccount" .Release.Namespace (include "es.serviceAccountName" .) -}}
{{- if and $sa $sa.imagePullSecrets -}}
{{- toYaml $sa.imagePullSecrets -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* ---------------------------------------------------------------------------
  集群发现地址

  seed_hosts 必须是 FQDN：本集群 ndots=5 且上游是外部 resolver，
  短名会间歇 NXDOMAIN，表现为节点时好时坏地加入不了集群。
--------------------------------------------------------------------------- */}}
{{- define "es.seedHosts" -}}
{{- $sts := include "es.fullname" . -}}
{{- $hl := include "es.headlessName" . -}}
{{- $ns := .Release.Namespace -}}
{{- $nodes := int (include "es.replicas" .) -}}
{{- $hosts := list -}}
{{- range $i := until $nodes -}}
{{- $hosts = append $hosts (printf "%s-%d.%s.%s.svc.cluster.local" $sts $i $hl $ns) -}}
{{- end -}}
{{- join "," $hosts -}}
{{- end -}}

{{/* cluster.initial_master_nodes：填 node.name，即 pod 名（ES 默认 node.name = hostname） */}}
{{- define "es.initialMasterNodes" -}}
{{- $sts := include "es.fullname" . -}}
{{- $nodes := int (include "es.replicas" .) -}}
{{- $m := list -}}
{{- range $i := until $nodes -}}
{{- $m = append $m (printf "%s-%d" $sts $i) -}}
{{- end -}}
{{- join "," $m -}}
{{- end -}}

{{/* 探针用的协议：开了 HTTP TLS 就是 https */}}
{{- define "es.httpScheme" -}}
{{- if .Values.tls.http.enabled -}}https{{- else -}}http{{- end -}}
{{- end -}}

{{/* ---------------------------------------------------------------------------
  探针命令

  - 用 curl 而不是 tcpSocket：能验证 HTTP 层 + 认证是否通过
  - -k 忽略证书校验：HTTP TLS 用的是自签 CA，探针只关心服务是否应答
  - 认证只在 security 开启时加，口令从容器环境变量取（来自 Secret）
  - 只认 200：red 状态的 ES 也返回 200，所以这校验的是「服务在」而不是
    「集群健康」—— 后者会让首次组建集群时所有 pod 互相等 Ready 而死锁
--------------------------------------------------------------------------- */}}
{{- define "es.probeCommand" -}}
code=$(curl -s -k -o /dev/null -w '%{http_code}' {{ if .Values.security.enabled }}-u "elastic:${ELASTIC_PASSWORD}" {{ end }}{{ include "es.httpScheme" . }}://127.0.0.1:{{ .Values.elasticsearch.port }}/_cluster/health); [ "$code" = "200" ]
{{- end -}}
