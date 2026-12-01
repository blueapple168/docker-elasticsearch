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

{{/* 集群模式返回 "true"，单机返回空串，可直接当布尔用 */}}
{{- define "es.isCluster" -}}
{{- if eq (toString .Values.architecture) "standalone" -}}{{- else -}}true{{- end -}}
{{- end -}}

{{- define "es.replicas" -}}
{{- if include "es.isCluster" . -}}
{{- int .Values.cluster.nodes -}}
{{- else -}}
1
{{- end -}}
{{- end -}}

{{- define "es.serviceName" -}}
{{- if include "es.isCluster" . -}}
{{- include "es.headlessName" . -}}
{{- else -}}
{{- include "es.fullname" . -}}
{{- end -}}
{{- end -}}

{{- define "es.image" -}}
{{- if .Values.image.registry -}}
{{- printf "%s/%s:%s" .Values.image.registry .Values.image.repository .Values.image.tag -}}
{{- else -}}
{{- printf "%s:%s" .Values.image.repository .Values.image.tag -}}
{{- end -}}
{{- end -}}

{{- define "es.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
{{- default (include "es.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
{{- default "default" .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{/* Ki/Mi/Gi/Ti 与 k/m/g/t 是 1024 进制，K/M/G/T 是 1000 进制，纯数字为字节 */}}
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

{{/* 优先级：jvm.heap 显式值 > limits.memory × heapRatio；结果夹在 [512, 31744] MiB */}}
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

{{- define "es.secretName" -}}
{{- if .Values.security.existingSecret -}}
{{- .Values.security.existingSecret -}}
{{- else -}}
{{- printf "%s-auth" (include "es.fullname" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{/* upgrade 时复用已有 Secret 里的密码，避免每次 helm upgrade 都换口令 */}}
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

{{- define "es.tlsSecretName" -}}
{{- if .Values.tls.existingSecret -}}
{{- .Values.tls.existingSecret -}}
{{- else -}}
{{- printf "%s-tls" (include "es.fullname" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{- define "es.tlsSelfSigned" -}}
{{- if and (not .Values.tls.existingSecret) .Values.tls.selfSigned.enabled -}}true{{- end -}}
{{- end -}}

{{- define "es.tlsUsed" -}}
{{- if or .Values.tls.transport.enabled .Values.tls.http.enabled -}}true{{- end -}}
{{- end -}}

{{/* 单张证书靠 SAN 覆盖全部 pod 身份，扩容时不需要补签 */}}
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

{{- define "es.tlsIpAddresses" -}}
{{- $ips := list "127.0.0.1" -}}
{{- range $ip := .Values.tls.selfSigned.extraIpAddresses -}}
{{- $ips = append $ips (toString $ip) -}}
{{- end -}}
{{- join "," (uniq $ips) -}}
{{- end -}}

{{/* 复用已存在的 Secret，避免 upgrade 换证书导致节点互不信任；本 helper 每个 release 只能求值一次 */}}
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
{{- /* splitList 返回 []string，genSignedCert 要 []interface{}，必须重建 */ -}}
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

{{/* 优先级：显式值 > is-default-class 注解 > prefer 子串匹配 > 名称排序首个 */}}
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

{{/* pullSecrets 留空时从 release 的 ServiceAccount 继承 */}}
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

{{/* 必须用 FQDN：集群 ndots=5，短名会间歇 NXDOMAIN，表现为节点时好时坏地加不进集群 */}}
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

{{/* 填 node.name，即 pod 名（ES 默认 node.name = hostname） */}}
{{- define "es.initialMasterNodes" -}}
{{- $sts := include "es.fullname" . -}}
{{- $nodes := int (include "es.replicas" .) -}}
{{- $m := list -}}
{{- range $i := until $nodes -}}
{{- $m = append $m (printf "%s-%d" $sts $i) -}}
{{- end -}}
{{- join "," $m -}}
{{- end -}}

{{- define "es.httpScheme" -}}
{{- if .Values.tls.http.enabled -}}https{{- else -}}http{{- end -}}
{{- end -}}

{{/* 只认 200：red 状态也返回 200，校验的是「服务在且认证通」，避免组建集群时互相等 Ready 死锁 */}}
{{- define "es.probeCommand" -}}
code=$(curl -s -k -o /dev/null -w '%{http_code}' {{ if .Values.security.enabled }}-u "elastic:${ELASTIC_PASSWORD}" {{ end }}{{ include "es.httpScheme" . }}://127.0.0.1:{{ .Values.elasticsearch.port }}/_cluster/health); [ "$code" = "200" ]
{{- end -}}
