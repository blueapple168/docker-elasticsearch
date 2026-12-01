# elasticsearch-7

Elasticsearch **7.17.29** 的 Helm chart，运行在国产信创基础镜像上（统信 UOS Server 20 / 银河麒麟 V11）。
一份 chart 支持两种部署形态，并内置密码认证、可选 TLS、按内存上限自动推算 JVM 堆。

| 能力 | 说明 |
|---|---|
| 部署模式 | `cluster`（默认 3 节点，自动组建集群）/ `standalone`（单机单实例） |
| JVM 堆 | 按 `resources.limits.memory × jvm.heapRatio` 自动推算，写进 `jvm.options.d/heap.options` |
| 密码认证 | 默认开启。密码可显式指定、自动生成或引用已有 Secret |
| TLS | 节点间 / 对外 HTTPS 各自独立开关；开启时 chart 自动签发 CA + 节点证书，**默认 100 年有效期** |
| 存储 | StorageClass 自动探测，PVC 由 StatefulSet 模板管理 |
| 校验 | `values.schema.json` 强制校验 + 模板内语义校验（节点数、比例、名称合法性） |
| 卸载 | `helm uninstall` 后自动回收 PVC / 密码 Secret / TLS 证书 / Hook RBAC |

## 基础镜像

| 变体 | tag 后缀 | 基础系统 | glibc | JDK |
|---|---|---|---|---|
| 统信 UOS | `-uos` | UOS Server 20（1070a） | 2.28 | Temurin 21（替换自带 22.0.2） |
| 银河麒麟 | `-kylin` | Kylin V11（2503） | 2.38 | Temurin 21（替换自带 22.0.2） |

7.17.29 自带的 JDK 是 **22.0.2**（不是早期 7.17 的 21），glibc 2.28 与 2.38 本来都满足。
镜像统一替换成 **Temurin 21 LTS**（21 是 7.17 支持的上限），两个变体一致。
注意 8.19 / 9.5 不能这么做 —— 那两个系列必须用 Temurin 25，8.19 在 21 上启动即崩。

镜像内已装 `analysis-ik`（中文分词）与 `repository-s3`（7.17 是独立插件，8.x 起才是内置 module），
同一 tag 同时支持 **x86_64 与 arm64**，`docker pull` 自动选架构。

## 前置条件

**宿主机必须调大 `vm.max_map_count`**，这是 ES 的硬性检查，不满足会直接拒绝启动：

```bash
sysctl -w vm.max_map_count=262144
echo 'vm.max_map_count=262144' >> /etc/sysctl.conf
```

不满足时的报错：

```
max virtual memory areas vm.max_map_count [65530] is too low, increase to at least [262144]
```

chart 不自动改这个值 —— 它需要 privileged 权限且会影响整个宿主机，
很多集群的安全策略会直接拒绝创建这样的 Pod，排查起来比手工 sysctl 麻烦得多。

## 安装

```bash
# 集群模式（默认 3 节点）
helm install es ./elasticsearch-7 -n elastic --create-namespace

# 单机模式
helm install es ./elasticsearch-7 -n elastic --create-namespace \
  --set architecture=standalone

# 指定密码与存储
helm install es ./elasticsearch-7 -n elastic --create-namespace \
  --set security.password='Es_2026#Prod' \
  --set persistence.storageClass=nfs-client \
  --set persistence.size=100Gi

# 集群 + 全链路 TLS（节点间 + 对外 HTTPS）
helm install es ./elasticsearch-7 -n elastic --create-namespace \
  --set tls.transport.enabled=true \
  --set tls.http.enabled=true
```

## 两种模式的差别

| 项 | cluster | standalone |
|---|---|---|
| 副本数 | `cluster.nodes`（默认 3） | 1 |
| discovery | `seed_hosts` + `initial_master_nodes` | `discovery.type=single-node` |
| 对外 Service | 只创建 headless（逐 pod 解析） | 额外创建 ClusterIP Service |
| PDB | 可启用 | 强制跳过（单 Pod 会永久阻塞驱逐） |
| 高可用 | 容忍 `(n-1)/2` 个节点故障 | 无，节点挂即不可用 |

集群模式至少 3 节点。chart 会直接拒绝 `cluster.nodes < 3`：2 节点的 quorum 是 2，
任一节点故障整个集群都无法写入（永久 red），这不是"降级可用"而是"必然不可用"。

## 模式切换

两种模式的数据布局不通用（集群模式的分片元数据在 standalone 下读不出来）。
切换必须新建 PVC：

```bash
helm uninstall es -n elastic
# 确认 PVC 已被 cleanup hook 删除（或手工删）
kubectl -n elastic get pvc
helm install es ./elasticsearch-7 -n elastic --set architecture=standalone
```

## StorageClass 自动探测

取值优先级：

1. `persistence.storageClass` 显式指定（填 `"-"` 表示显式使用 `storageClassName: ""`）
2. 集群里带 `storageclass.kubernetes.io/is-default-class=true` 注解的 StorageClass
3. 按 `persistence.autoDetect.prefer` 的子串顺序匹配（默认 `nfs` → `local-path` → `csi` → `nfs-client`）
4. 名称排序后的第一个 StorageClass
5. 都没有 → 不写 `storageClassName`，回落到集群默认行为

`helm template` 离线渲染时 `lookup` 返回空，只能走第 1 条，属预期行为。

## 验证

```bash
# 1. 等就绪（首次组建集群 3 节点大约 1~3 分钟）
kubectl -n elastic get pods -l app.kubernetes.io/instance=es -w

# 2. 集群健康
kubectl -n elastic exec -it es-elasticsearch-7-0 -- \
  curl -sk -u "elastic:${ELASTIC_PASSWORD}" https://localhost:9200/_cluster/health?pretty

# 3. 节点与分片
kubectl -n elastic exec -it es-elasticsearch-7-0 -- \
  curl -sk -u "elastic:${ELASTIC_PASSWORD}" https://localhost:9200/_cat/nodes?v

# 4. 中文分词（验证 analysis-ik 生效）
kubectl -n elastic exec -it es-elasticsearch-7-0 -- \
  curl -sk -u "elastic:${ELASTIC_PASSWORD}" -X POST \
    https://localhost:9200/_analyze -H 'Content-Type: application/json' \
    -d '{"analyzer":"ik_max_word","text":"中国石油天然气集团有限公司"}'

# 5. JVM 实际堆大小（应与 chart 计算值一致）
kubectl -n elastic exec -it es-elasticsearch-7-0 -- \
  cat /usr/share/elasticsearch/config/jvm.options.d/heap.options
```

## 关键参数

### 部署与镜像

| 参数 | 默认 | 说明 |
|---|---|---|
| `architecture` | `cluster` | `cluster` / `standalone` |
| `cluster.nodes` | `3` | 节点数，集群模式最少 3 |
| `cluster.useInitialMasterNodes` | `true` | 是否写 `cluster.initial_master_nodes` |
| `cluster.roles` | `[]` | `node.roles`，留空 = 全部角色 |
| `image.registry` | `mcr.dev.mop.cnpc:8443` | 镜像仓库 |
| `image.repository` | `library/elasticsearch` | 镜像名 |
| `image.tag` | `7.17.29-uos` | `-uos` / `-kylin` |

### JVM

| 参数 | 默认 | 说明 |
|---|---|---|
| `jvm.heap` | `""` | 显式堆大小（如 `2g`）。留空则自动推算 |
| `jvm.heapRatio` | `0.5` | 堆 = `limits.memory × 该值` |
| `jvm.maxHeap` | `31744m` | 堆上限，超过即截断 |
| `jvm.extraOptions` | `""` | 追加到 `heap.options` 的其他 JVM 参数 |
| `resources.limits.memory` | `4Gi` | **JVM 堆的计算依据**，改它会改堆 |

### 安全

| 参数 | 默认 | 说明 |
|---|---|---|
| `security.enabled` | `true` | 是否开启 xpack.security |
| `security.password` | `""` | elastic 密码，留空自动生成 24 位随机 |
| `security.existingSecret` | `""` | 引用已有 Secret（填名称，不是密码） |
| `security.existingSecretPasswordKey` | `elastic-password` | Secret 里的 key |
| `security.keepSecretOnUninstall` | `false` | 卸载时是否保留密码 Secret |

### TLS

| 参数 | 默认 | 说明 |
|---|---|---|
| `tls.transport.enabled` | `false` | 节点间通信加密（9300） |
| `tls.transport.verificationMode` | `certificate` | `full` / `certificate` / `none` |
| `tls.http.enabled` | `false` | 对外 HTTPS（9200） |
| `tls.selfSigned.validityDays` | `36500` | 证书有效期（天），36500 = 100 年 |
| `tls.selfSigned.caCommonName` | `elasticsearch-ca` | CA 通用名 |
| `tls.selfSigned.nodeCommonName` | `elasticsearch-node` | 节点证书通用名 |
| `tls.selfSigned.extraDnsNames` | `[]` | 追加的 DNS SAN（如对外域名） |
| `tls.selfSigned.extraIpAddresses` | `[]` | 追加的 IP SAN |
| `tls.existingSecret` | `""` | 使用已有证书 Secret（需含 `ca.crt` / `node.crt` / `node.key`） |

### 存储与调度

| 参数 | 默认 | 说明 |
|---|---|---|
| `persistence.enabled` | `true` | 是否用 PVC |
| `persistence.size` | `30Gi` | 单节点容量 |
| `persistence.storageClass` | `""` | 留空自动探测，`"-"` 表示显式置空 |
| `resources.limits.memory` | `4Gi` | 内存上限（决定堆大小） |
| `podAntiAffinity.enabled` | `true` | 是否分散到不同宿主机 |
| `podAntiAffinity.type` | `soft` | `soft` / `hard` |
| `updateStrategy.type` | `RollingUpdate` | `OnDelete` 需手工删 Pod |

### 其他

| 参数 | 默认 | 说明 |
|---|---|---|
| `elasticsearch.mlEnabled` | `false` | 是否启用 ML |
| `elasticsearch.geoipDownloader` | `false` | 内网必须关闭，否则日志刷堆栈 |
| `elasticsearch.config` | `{}` | 任意 ES 配置项（key 写点号形式） |
| `elasticsearch.extraEnv` | `[]` | 额外环境变量 |
| `networkPolicy.enabled` | `false` | 只放行同 release 与同命名空间 |
| `podDisruptionBudget.enabled` | `false` | 集群模式有效 |
| `cleanup.enabled` | `true` | 卸载时自动回收 PVC 与 Secret |

## JVM 内存怎么算的

```
heap = resources.limits.memory × jvm.heapRatio      # 默认 × 0.5
heap = clamp(heap, 512MiB, jvm.maxHeap)             # 下限 512MiB，上限 31744MiB
```

渲染结果写进 ConfigMap，挂到 `/usr/share/elasticsearch/config/jvm.options.d/heap.options`：

```
-Xms2048m
-Xmx2048m
```

几个关键点：

- **为什么是 50%**：ES 除堆之外还要用 off-heap —— Lucene 的 mmap 索引文件、Netty direct buffer、
  线程栈、JVM 自身。堆贴着 limit 设，压测时会被 cgroup OOMKilled（退出码 137），
  而且日志里看不到 ES 自己的报错，只有 kubelet 的 `OOMKilled`。
- **为什么上限 31GiB**：超过约 32GiB 后 JVM 的 compressed oops 失效，对象指针从 4 字节变 8 字节，
  同样的数据占用更多内存，堆再大反而更慢。
- **为什么用 `jvm.options.d` 而不是 `ES_JAVA_OPTS`**：`jvm.options.d/*.options` 在 `jvm.options`
  之后解析，JVM 取最后一个 `-Xms/-Xmx`，而且 ES 的启动器检测到已有这两个参数后就不再套用自己的
  ergonomics。用独立文件比塞环境变量干净，也不会出现在 `ps` 里。

实测对照：

| `limits.memory` | `heapRatio` | 堆 |
|---|---|---|
| `2Gi` | 0.5 | `1024m` |
| `4Gi` | 0.5 | `2048m` |
| `8Gi` | 0.5 | `4096m` |
| `16Gi` | 0.5 | `8192m` |
| `64Gi` | 0.5 | `31744m`（触顶） |
| `8000Mi` | 0.75 | `6000m` |
| `512Mi` | 0.5 | `512m`（保底） |

## 密码

**密码只在集群首次初始化时生效。** 机制是官方 entrypoint 把 `ELASTIC_PASSWORD`
写进 keystore 的 `bootstrap.password`，ES 首次启动时用它初始化 `elastic` 用户。

集群建好后再改 `security.password` 再 upgrade，**不会**修改已有用户口令 —— 新密码只是
写进了 keystore，而 `elastic` 用户的口令早就落盘了。

### 取密码

```bash
kubectl -n elastic get secret es-elasticsearch-7-auth \
  -o jsonpath='{.data.elastic-password}' | base64 -d; echo
```

### 修改密码

集群已存在时改密码要用 ES 自己的 API，不要靠改 values：

```bash
kubectl -n elastic exec -it es-elasticsearch-7-0 -- \
  curl -sk -u "elastic:<旧密码>" -X POST \
    "https://localhost:9200/_security/user/elastic/_password" \
    -H 'Content-Type: application/json' \
    -d '{"password":"<新密码>"}'
```

然后同步更新 Secret（否则下次 Pod 重建时 entrypoint 写进 keystore 的还是旧值）：

```bash
kubectl -n elastic patch secret es-elasticsearch-7-auth \
  -p "{\"data\":{\"elastic-password\":\"$(printf '%s' '<新密码>' | base64 -w0)\"}}"
```

## TLS

两个通道各自独立：

| 通道 | 端口 | 作用 |
|---|---|---|
| `tls.transport` | 9300 | 节点间通信。不开的话同网段任何进程都能伪造节点加入集群 |
| `tls.http` | 9200 | 对外 REST API |

### 证书怎么来的

chart 用 Helm 内置的 `genCA` / `genSignedCert` 签发：

- **一张 CA**（默认 100 年）+ **一张节点证书**（默认 100 年，同一张给所有节点用）
- 节点证书的 SAN 覆盖：每个 pod 的 FQDN / 短 FQDN / 短名 / pod 名、Service 名、`localhost`、`127.0.0.1`
- 证书存进 `<release>-elasticsearch-7-tls` Secret，key 为 `ca.crt` / `ca.key` / `node.crt` / `node.key`
- **通过 `lookup` 复用已存在的 Secret**：`helm upgrade` 不会换证书

为什么用"一张证书覆盖所有 pod"而不是每节点一张：省掉 N 个 Secret 和 N 套挂载，
滚动扩容时不用补签；SAN 是静态可枚举的（pod 名由 StatefulSet 序号决定），完全够用。

**要轮换证书**，显式删掉 Secret 再 upgrade（注意：所有节点会同时重启，且客户端需要重新信任新 CA）：

```bash
kubectl -n elastic delete secret es-elasticsearch-7-tls
helm upgrade es ./elasticsearch-7 -n elastic --reuse-values
```

### 导出 CA 给客户端

```bash
kubectl -n elastic get secret es-elasticsearch-7-tls \
  -o jsonpath='{.data.ca\.crt}' | base64 -d > es-ca.crt
openssl x509 -in es-ca.crt -noout -subject -dates
```

### 用 CA 访问（走完整校验）

```bash
curl --cacert es-ca.crt -u elastic:<密码> \
  https://es-elasticsearch-7-0.es-elasticsearch-7-headless.elastic.svc.cluster.local:9200
```

`curl -k` 也能通，但跳过校验等于放弃了 TLS 的主要价值（防中间人）。

### 接入企业 CA

如果公司有统一 CA，把证书做成 Secret 再引用即可，chart 不会自签：

```bash
kubectl -n elastic create secret generic es-tls \
  --from-file=ca.crt=ca.pem \
  --from-file=node.crt=node.pem \
  --from-file=node.key=node-key.pem

helm install es ./elasticsearch-7 -n elastic \
  --set tls.transport.enabled=true \
  --set tls.existingSecret=es-tls
```

节点证书的 SAN 必须包含所有 pod 的 FQDN（`<sts>-<i>.<headless>.<ns>.svc.cluster.local`），
否则把 `verificationMode` 设成 `certificate`（只验链，不验主机名）。

## 集群运维

### 滚动重启

StatefulSet 用 `podManagementPolicy: Parallel`，这是**必须**的：`cluster.initial_master_nodes`
列了全部节点，ES 要凑够 quorum 才选出 master。OrderedReady 下 0 号 pod 单独启动永远凑不齐
quorum，永远不 Ready，后续 pod 也就永远不会创建 —— 集群永远建不起来。

代价是 `RollingUpdate` 会**同时**重建全部 pod。生产建议：

```bash
# 改成手工更新，逐个重启
helm upgrade es ./elasticsearch-7 -n elastic --reuse-values \
  --set updateStrategy.type=OnDelete

# 之后按序号从大到小逐个删
kubectl -n elastic delete pod es-elasticsearch-7-2
kubectl -n elastic rollout status statefulset/es-elasticsearch-7 --timeout=10m
kubectl -n elastic delete pod es-elasticsearch-7-1
kubectl -n elastic delete pod es-elasticsearch-7-0
```

### 扩容

```bash
helm upgrade es ./elasticsearch-7 -n elastic --reuse-values --set cluster.nodes=5
```

新增 pod 会用 `seed_hosts` 加入集群。注意 `cluster.initial_master_nodes` 仍列着旧的 3 个节点，
这不影响运行（该配置只在集群完全没有持久化状态时才用），但节点数变化后建议关掉：

```bash
--set cluster.useInitialMasterNodes=false
```

### 分片分配与副本

新建索引默认 1 主 1 副本。3 节点集群能容忍 1 个节点故障；
`number_of_replicas` 设为 2 才能容忍 2 个节点故障，但存储要 3 倍。

## 卸载清理

`helm uninstall` 只删它渲染出来的对象，StatefulSet `volumeClaimTemplates` 生成的 PVC
不归 helm 管，会永久残留。chart 挂了一个 `post-delete` Hook Job 做完整回收：

1. 等所有 pod 退出（最多 `cleanup.waitTimeoutSeconds`）
2. 删除 PVC（按标签 + 按 `data-<sts>-<i>` 逐个兜底）
3. 复核 PVC 是否真的释放
4. 删除密码 Secret（`security.keepSecretOnUninstall=true` 时保留）
5. 删除 TLS 证书 Secret（仅当是 chart 自签的）
6. 删除 Hook 自身的 RBAC

要保留数据就关掉它：

```bash
helm uninstall es -n elastic --set cleanup.enabled=false
```

## 设计要点

### 配置为什么走环境变量而不是挂载 elasticsearch.yml

镜像里有个 `es-xpack-setup.sh`，启动时要把 xpack 安全配置写进 `elasticsearch.yml` 的
受管块（带 BEGIN/END 标记，每次启动整块重写，幂等）。如果 chart 把 `elasticsearch.yml`
整份挂成只读 ConfigMap，这个脚本就写不进去，安全配置全部失效。

所以 chart 用官方 entrypoint 的另一个机制：**形如 `xxx.yyy.zzz` 的环境变量会被
转成 `-Ekey=value` 交给 ES**，优先级高于 `elasticsearch.yml`。这样两边互不干扰：

- 静态配置（`cluster.name` / `discovery.*` / `node.roles` / `xpack.ml.enabled` …）→ 环境变量
- 安全配置（xpack TLS）→ `es-xpack-setup.sh` 写 yml 受管块
- JVM → `jvm.options.d/heap.options`（ConfigMap）

### 为什么没有 `xpack.security.autoconfiguration.enabled`

这个配置项是 8.x 才引入的。8.x/9.x 有个特性：security 开着但没配 TLS 时，ES 会**自己生成**
一套自签证书写进 data 目录，每次重建数据卷就换一次证书，客户端信任关系全废 —— 所以 8.x 的
chart 必须显式关掉它。

7.17 没有这个配置项，写进去会因「未知配置」直接启动失败；7.17 也不存在自动生成证书的行为。
所以 7.17 的 chart 变体里**完全没有**这一行环境变量，这是三个 chart 唯一的模板差异。

### headless Service 的 `publishNotReadyAddresses`

必须为 `true`。ES 靠 `seed_hosts` 互相发现，如果 DNS 只返回 Ready 的 pod，
所有节点在启动阶段都解析不到对方，集群永远建不起来（互相等死锁）。

### 探针为什么只认 200

`_cluster/health` 在 red 状态也返回 200，所以探针实际校验的是「HTTP 服务在、认证通过」，
而不是「集群健康」。后者会让首次组建集群时所有 pod 互相等 Ready 而死锁。

要监控集群健康度，用 `_cluster/health?wait_for_status=yellow` 配合外部监控，
不要塞进 readinessProbe。

### `enableServiceLinks: false`

ES 的 entrypoint 会 `grep` 全部环境变量做 `-E` 解析。关掉 service links 可以少注入
几十个 `KUBERNETES_*` 变量，启动更快，`kubectl exec env` 排查时也清爽。

## 与官方 elastic/elasticsearch chart 的差异

| 项 | 官方 chart | 本 chart |
|---|---|---|
| 依赖 | 无（但模板复杂，含多角色分组） | 无，模板自带 |
| 配置来源 | 整份 `elasticsearch.yml` 挂 ConfigMap | 点号环境变量 + 受管块（见上） |
| JVM | 手工设 `esConfig` 或 `ES_JAVA_OPTS` | 按 limit × ratio 自动推算 |
| TLS | 需手工跑 `elasticsearch-certutil` 生成后建 Secret | chart 自签，默认 100 年，upgrade 不换证书 |
| 密码 | 手工设 Secret | 可自动生成并复用 |
| 卸载 | PVC 残留 | post-delete Hook 全量回收 |
| 基础镜像 | Ubuntu / ubi9-minimal | UOS Server 20 / Kylin V11 |

## 相关 chart

| chart | 版本 | 镜像 tag |
|---|---|---|
| `elasticsearch-7` | 7.17.29 | `7.17.29-uos` / `7.17.29-kylin` |
| `elasticsearch-7` | 7.17.29 | `7.17.29-uos` / `7.17.29-kylin` |
| `elasticsearch-9` | 9.5.7 | `9.5.7-uos` / `9.5.7-kylin` |

三个 chart 的模板逻辑完全一致，差异只有：默认镜像 tag、`appVersion`、
以及 7.17 没有 `xpack.security.autoconfiguration.enabled` 这一项。
