{{- /*
  values 语义校验。

  helm lint / install / upgrade 都会执行这里；不通过就 fail，渲染直接中止。
  目的是把「k8s API Server 抛出的晦涩报错」或「ES 启动后才发现的问题」
  换成「告诉用户该改哪个字段」—— 例如把密码填进 security.existingSecret 时，
  原生报错是
    StatefulSet ... env[7].valueFrom.secretKeyRef.name: Invalid value: "xxx":
    a lowercase RFC 1123 subdomain must consist of ...
  看不出问题在哪。
*/ -}}

{{- define "es.validate" -}}
{{- $arch := toString .Values.architecture -}}
{{- if not (has $arch (list "cluster" "standalone")) -}}
  {{- fail (printf "\n[values 校验失败] architecture = %q 不合法。\n只能是 cluster（集群模式）或 standalone（单机模式）。\n" $arch) -}}
{{- end -}}

{{- /* Secret 名称必须符合 RFC 1123 subdomain */ -}}
{{- $existing := .Values.security.existingSecret -}}
{{- if $existing -}}
  {{- if not (regexMatch "^[a-z0-9]([-a-z0-9.]*[a-z0-9])?$" (toString $existing)) -}}
    {{- fail (printf "\n[values 校验失败] security.existingSecret = %q 不是合法的 Secret 名称。\nSecret 名称只能包含小写字母、数字、'-' 和 '.'，且必须以字母或数字开头结尾。\n如果你是想设置密码，请填 security.password；\nsecurity.existingSecret 只用来引用一个【已经存在】的 Secret 的名字，留空表示由本 chart 自己创建。\n" (toString $existing)) -}}
  {{- end -}}
{{- end -}}

{{- $tlsExisting := .Values.tls.existingSecret -}}
{{- if $tlsExisting -}}
  {{- if not (regexMatch "^[a-z0-9]([-a-z0-9.]*[a-z0-9])?$" (toString $tlsExisting)) -}}
    {{- fail (printf "\n[values 校验失败] tls.existingSecret = %q 不是合法的 Secret 名称。\n只能包含小写字母、数字、'-' 和 '.'。\n" (toString $tlsExisting)) -}}
  {{- end -}}
{{- end -}}

{{- /* 覆盖名称同样会进对象名，提前校验 */ -}}
{{- with .Values.fullnameOverride -}}
  {{- if not (regexMatch "^[a-z0-9]([-a-z0-9.]*[a-z0-9])?$" (toString .)) -}}
    {{- fail (printf "\n[values 校验失败] fullnameOverride = %q 不是合法的资源名称。\n只能包含小写字母、数字、'-' 和 '.'，且必须以字母或数字开头结尾（例如 es-prod）。\n" (toString .)) -}}
  {{- end -}}
{{- end -}}

{{- /* 集群规模：1 节点没有意义（用 standalone），2 节点无法容忍任何故障 */ -}}
{{- if include "es.isCluster" . -}}
  {{- $n := int .Values.cluster.nodes -}}
  {{- if lt $n 3 -}}
    {{- fail (printf "\n[values 校验失败] cluster.nodes = %d，集群模式至少需要 3 个节点。\n原因：master 选举需要多数派（quorum = n/2 + 1）。\n  1 个节点 → quorum 1，但那就不是集群，请改用 architecture=standalone；\n  2 个节点 → quorum 2，任何一个节点故障整个集群都无法写入（永久 red）。\n生产环境推荐 3 或 5 个节点。\n" $n) -}}
  {{- end -}}
{{- end -}}

{{- /* JVM 比例
       注意不能写 `| default 0.5`：sprig 的 default 会把 0 当作空值替换掉，
       用户显式设 heapRatio=0 时校验就永远不触发了。 */ -}}
{{- $ratio := 0.5 -}}
{{- if not (kindIs "invalid" .Values.jvm.heapRatio) -}}
{{- $ratio = float64 .Values.jvm.heapRatio -}}
{{- end -}}
{{- if or (le $ratio 0.0) (gt $ratio 1.0) -}}
  {{- fail (printf "\n[values 校验失败] jvm.heapRatio = %v 超出范围。\n取值必须在 (0, 1] 之间。\n  0.5 = 堆占容器内存上限的一半（推荐，留一半给 Lucene mmap 与 off-heap）；\n  1.0 = 堆等于内存上限，几乎必然被 cgroup OOMKilled（退出码 137）。\n" $ratio) -}}
{{- end -}}

{{- /* 证书有效期 */ -}}
{{- if lt (int .Values.tls.selfSigned.validityDays) 1 -}}
  {{- fail "\n[values 校验失败] tls.selfSigned.validityDays 必须 >= 1（单位：天）。默认 36500 = 100 年。\n" -}}
{{- end -}}

{{- /* 开了 TLS 但没有任何证书来源 */ -}}
{{- if and (include "es.tlsUsed" .) (not .Values.tls.existingSecret) (not .Values.tls.selfSigned.enabled) -}}
  {{- fail "\n[values 校验失败] 已开启 TLS，但既没有 tls.existingSecret，也关闭了 tls.selfSigned.enabled。\n请二选一：\n  - 让 chart 自签：tls.selfSigned.enabled=true（默认）；\n  - 或提供已有 Secret：tls.existingSecret=<Secret 名称>，其中需含 ca.crt / node.crt / node.key。\n" -}}
{{- end -}}

{{- /* 名称长度：StatefulSet 名 + "-headless" 后缀要能被 63 字符截断逻辑消化 */ -}}
{{- $headless := include "es.headlessName" . -}}
{{- if gt (len $headless) 63 -}}
  {{- fail (printf "\n[values 校验失败] 生成的 headless Service 名称过长（%d 字符）：%s\n请缩短 fullnameOverride。\n" (len $headless) $headless) -}}
{{- end -}}
{{- end -}}
