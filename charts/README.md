# Elasticsearch 信创镜像 —— Helm charts

三个 chart 分别对应三个 Elasticsearch 系列，模板逻辑完全一致，差异只有默认镜像 tag、
`appVersion`，以及 7.17 没有 `xpack.security.autoconfiguration.enabled` 这一项。

| chart | ES 版本 | 默认镜像 | 备注 |
|---|---|---|---|
| `elasticsearch-7` | 7.17.29 | `mcr.dev.mop.cnpc:8443/library/elasticsearch:7.17.29-uos` | 替换为 Temurin 21 |
| `elasticsearch-8` | 8.19.26 | `mcr.dev.mop.cnpc:8443/library/elasticsearch:8.19.26-uos` | 替换为 Temurin 25（自带 JDK 27 要求 glibc ≥ 2.34） |
| `elasticsearch-9` | 9.5.7 | `mcr.dev.mop.cnpc:8443/library/elasticsearch:9.5.7-uos` | 同 8.19，替换为 Temurin 25 |

三个系列的镜像都替换了自带 JDK（UOS / 麒麟 两个变体都换）：7.17 → Temurin 21，
8.19/9.5 → Temurin 25。

镜像来自内网仓库 `mcr.dev.mop.cnpc:8443`，namespace `library`，由
`image.registry` + `image.repository` + `image.tag` 三段拼出。tag 后缀
`-uos` = 统信 UOS Server 20，`-kylin` = 银河麒麟 V11（需自行同步到仓库）。
同一 tag 同时支持 x86_64 与 arm64，`docker pull` 自动选架构。

> 内网仓库需要认证：先在命名空间里建好 docker-registry 类型的 Secret，再通过
> `--set image.pullSecrets[0].name=<Secret 名称>` 传入；留空时会自动继承
> release 所用 ServiceAccount 上的 `imagePullSecrets`。

## 四个核心能力

### 1. JVM 堆按容器内存上限自动推算

```
heap = clamp(resources.limits.memory × jvm.heapRatio, 512MiB, jvm.maxHeap)
```

默认比例 0.5、上限 31744MiB（超过约 32GiB 后 JVM 的 compressed oops 失效）。
结果写进 `jvm.options.d/heap.options`，改 `limits.memory` 就自动改堆，不用两处维护。

| `limits.memory` | 堆 |
|---|---|
| `2Gi` | `1024m` |
| `4Gi` | `2048m` |
| `8Gi` | `4096m` |
| `16Gi` | `8192m` |
| `64Gi` | `31744m`（触顶） |

### 2. 创建集群时带密码

`security.enabled` 默认 `true`。密码可以：

- 显式指定：`--set security.password='Es_2026#Prod'`
- 自动生成：留空，24 位随机，从 Secret 取回
- 引用已有：`--set security.existingSecret=<Secret 名称>`

注意密码只在**集群首次初始化**时生效（官方 entrypoint 写进 keystore 的 `bootstrap.password`）。
集群建好后再改 values 不会改已有用户口令，要用 `_security/user/elastic/_password` API。

### 3. 可选集群间 TLS，证书默认 100 年

```bash
--set tls.transport.enabled=true     # 节点间通信（9300）
--set tls.http.enabled=true          # 对外 HTTPS（9200）
```

chart 用 Helm 内置 `genCA` / `genSignedCert` 签发一张 CA + 一张节点证书：

- 有效期 `tls.selfSigned.validityDays`，默认 **36500 天 = 100 年**
- 节点证书 SAN 覆盖全部 pod 的 FQDN / 短名 / pod 名、Service 名、`localhost`、`127.0.0.1`
- 通过 `lookup` 复用已存在的 Secret，`helm upgrade` 不会换证书
- 也可接企业 CA：`--set tls.existingSecret=<含 ca.crt/node.crt/node.key 的 Secret>`

### 4. 参照 redis-cluster 的工程规范

与 `docker-library-redis/charts/redis-cluster` 保持同一套约定：

| 文件 | 作用 |
|---|---|
| `values.yaml` | 全字段带 `# --` 注释，可读性优先 |
| `values.schema.json` | `helm lint/install/upgrade` 强制校验，字段类型与枚举 |
| `values.descriptor.yaml` | 平台安装表单（ALM / Tectonic descriptor），中英文标签 |
| `templates/_validate.tpl` | 语义校验，把晦涩的 k8s 报错换成"该改哪个字段" |
| `templates/cleanup-hook.yaml` | `post-delete` Hook 回收 PVC / Secret / TLS 证书 / RBAC |
| StorageClass 自动探测 | 显式值 > 默认 SC > prefer 子串匹配 > 名称首个 |
| 镜像拉取凭证继承 | `image.pullSecrets` 为空时从 ServiceAccount 继承 |

## 快速开始

```bash
# 集群模式（3 节点，自动组建，带密码）
helm install es ./elasticsearch-8 -n elastic --create-namespace \
  --set security.password='Es_2026#Prod'

# 单机模式
helm install es ./elasticsearch-8 -n elastic --create-namespace \
  --set architecture=standalone

# 集群 + 全链路 TLS
helm install es ./elasticsearch-8 -n elastic --create-namespace \
  --set tls.transport.enabled=true --set tls.http.enabled=true
```

**宿主机必须先调大 `vm.max_map_count`**，否则 ES 直接拒绝启动：

```bash
sysctl -w vm.max_map_count=262144
echo 'vm.max_map_count=262144' >> /etc/sysctl.conf
```

## 校验

```bash
# 语法与 values 校验
helm lint ./elasticsearch-8

# 渲染检查
helm template es ./elasticsearch-8 -n elastic --set security.password='Es_2026#Test'

# 打包
helm package ./elasticsearch-8
```

## 目录

```
charts/
  elasticsearch-7/
    Chart.yaml
    values.yaml                # 全部可调参数（带注释）
    values.schema.json         # JSON Schema 校验
    values.descriptor.yaml     # 平台表单描述
    README.md                  # 详细使用说明
    templates/
      _helpers.tpl             # 名称/标签/堆计算/证书/发现地址
      _validate.tpl            # 语义校验
      configmap.yaml           # jvm.options.d/heap.options
      secret.yaml              # elastic 密码
      tls-secret.yaml          # 自签 CA + 节点证书
      headless-svc.yaml        # 集群发现用（publishNotReadyAddresses）
      service.yaml             # 单机模式对外 Service
      statefulset.yaml         # 主工作负载
      pdb.yaml
      networkpolicy.yaml
      serviceaccount.yaml
      cleanup-hook.yaml        # 卸载清理
      NOTES.txt                # 安装后提示
  elasticsearch-8/             # 同上
  elasticsearch-9/             # 同上
```

每个 chart 的详细说明见各自目录下的 `README.md`。
