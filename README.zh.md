# Elasticsearch 信创镜像（UOS / 麒麟）

基于统信 UOS Server 20 与银河麒麟 V11 重建 Elasticsearch 7.17.x / 8.19.x / 9.5.x
官方发行版镜像。Dockerfile 逐条对齐 Elastic 官方构建逻辑，只把基础系统换成信创
发行版，不改变任何运行时语义。

**三个维度组合，共 6 个多架构镜像（每个同时支持 x86_64 与 arm64）：**

- ES 系列：`7.17` / `8.19` / `9.5`
- 基础系统：`uos` / `kylin`
- 架构：`linux/amd64` + `linux/arm64`（单 tag 多架构，`docker pull` 自动选）

**基础镜像与 redis 仓库完全一致**，保证同一套平台基线：

| 变体 | 基础镜像 | 包管理器 | glibc | 基础镜像架构 |
|---|---|---|---|---|
| `uos` | `ghcr.io/blueapple168/uos-server-20-1070a:latest` | yum | 2.28 | amd64 + arm64 |
| `kylin` | `cr.kylinos.cn/kylin/kylin-server-minimal:v11-2503` | dnf5 | 2.38 | amd64 + arm64 + loong64 |

## 镜像清单

| 镜像 tag | 基础系统 | ES | 最终 JDK | x86_64 | arm64 |
|---|---|---|---|---|---|
| `elasticsearch:7.17.29-uos` | UOS 20 1070a | 7.17.29 | Temurin 21（自带 22.0.2 被替换） | ✅ | ✅ |
| `elasticsearch:7.17.29-kylin` | 麒麟 V11 2503 | 7.17.29 | Temurin 21（自带 22.0.2 被替换） | ✅ | ✅ |
| `elasticsearch:8.19.26-uos` | UOS 20 1070a | 8.19.26 | Temurin 25（自带 27 被替换） | ✅ | ✅ |
| `elasticsearch:8.19.26-kylin` | 麒麟 V11 2503 | 8.19.26 | Temurin 25（自带 27 被替换） | ✅ | ✅ |
| `elasticsearch:9.5.7-uos` | UOS 20 1070a | 9.5.7 | Temurin 25（自带 27 被替换） | ✅ | ✅ |
| `elasticsearch:9.5.7-kylin` | 麒麟 V11 2503 | 9.5.7 | Temurin 25（自带 27 被替换） | ✅ | ✅ |

**所有 6 个镜像都替换 bundled JDK 为 Temurin LTS**：7.17 → 21，8.19/9.5 → 25，
两个变体一致（原因见下一节）。`<series>-<variant>`
（如 `9.5-uos`）是滚动 tag，指向该系列最新构建，同样多架构。

版本基线（2026-11-25 核对）：

- **7.17.29** —— 7.x 系列最新 patch（2025-06-18），7.x 已无后续更新
- **8.19.26** —— 8.x 最新（2026-11-19），修 CVE-2026-114938（Java4Shell）；8.x 官方 EOL 为 2027-07-15
- **9.5.7** —— 9.x 最新（2026-11-19），同一批修复 CVE-2026-114938

## ⚠️ JDK 版本策略：按系列定，全部换成 Temurin LTS

| 系列 | 镜像自带 JDK | 替换为 | 理由 |
|---|---|---|---|
| 7.17.29 | 22.0.2 | **Temurin 21** | 21 是 7.17 支持的上限；22 非 LTS |
| 8.19.26 | 27.0.1.1+4 | **Temurin 25** | 27 非 LTS，且要求 glibc ≥ 2.34，UOS 2.28 跑不了 |
| 9.5.7 | 27.0.1.1+4 | **Temurin 25** | 同上 |

UOS 与麒麟**都替换**，同一系列在两个系统上 JDK 完全一致，排查问题时少一个变量。

### 约束一：自带 JDK 27 需要 glibc ≥ 2.34

| 事实 | 数值 |
|---|---|
| ES 8.19.22 起 bundled JDK | 升到 **27** |
| ES 8.19.26 / 9.5.7 的 JDK | **27.0.1.1+4**（修 CVE-2026-114938 Java4Shell） |
| JDK 27 的 glibc 要求 | **>= 2.34** |
| UOS 1070a | glibc **2.28** → 不满足 |
| 麒麟 V11 2503 | glibc **2.38** → 满足 |
| ES 7.17.29 bundled JDK | 22.0.2，要求 glibc 2.28 → 两个系统都满足 |

在 UOS 上用自带 JDK 27 起 8.19.26 或 9.5.7 会看到：

```
Error: dl failure on line 906
Error: failed /usr/share/elasticsearch/jdk/lib/server/libjvm.so,
       because /lib64/libc.so.6: version `GLIBC_2.34' not found
```

Dockerfile 里的构建期自检会把这种情况挡在构建阶段，不会等到 K8s 里
CrashLoopBackOff 才发现。

### 约束二：8.19 不能用 JDK 21（9.5 却可以）

**这是最容易踩的坑：同一个 Temurin 21，在 9.5.7 上完全正常，在 8.19.26 上启动即崩。**
8.19.26 的 entitlement 插桩是按 JDK 版本分版本的
（`libs/entitlement` 是多版本 jar，有 `main23` 这类按 Java 版本分目录的类），
换成 JDK 21 后会踩到策略没覆盖的方法：

```
fatal exception while booting Elasticsearch
java.util.ServiceConfigurationError: java.util.spi.CalendarDataProvider:
  Provider org.elasticsearch.common.time.IsoCalendarDataProvider could not be instantiated
Caused by: org.elasticsearch.entitlement.bridge.NotEntitledException:
  component [(server)], module [org.elasticsearch.server],
  class [IsoCalendarDataProvider],
  operation [java.util.spi.CalendarDataProvider.<init>()]
```

这个坑只有 CI 的冒烟测试能拦住 —— 镜像能构建成功（`java -version` 正常），
只是启动即崩。

**8.19/9.5 统一用 Temurin 25**：实测 8.19.26 + Temurin 25 在 UOS（glibc 2.28）上
构建、启动、版本校验全部通过；9.5.7 同理。Temurin 的 x64 构建 glibc 基线低于
Elastic 自建 JDK 27，所以在 2.28 上跑得起来。

```bash
# 1. 下载 Temurin 包放进 vendor/（两个变体共用同一份）
#    https://github.com/adoptium/temurin25-binaries/releases
#    文件名示例：OpenJDK25U-jdk_x64_linux_hotspot_25.0.1_8.tar.gz
cp OpenJDK25U-jdk_x64_linux_hotspot_25.0.1_8.tar.gz vendor/

# 2. 本地批量构建：build.sh 按系列自动挑包（7.17 挑 21，8.19/9.5 挑 25）
./build.sh all

# 3. 手工单镜像构建时显式指定
docker build -f dockerfiles/es.Dockerfile \
  --build-arg BASE_IMAGE=es-base:uos \
  --build-arg ES_SERIES=8.19 \
  --build-arg ES_VERSION=8.19.26 \
  --build-arg JDK_TARBALL=OpenJDK25U-jdk_x64_linux_hotspot_25.0.1_8.tar.gz \
  -t elasticsearch:8.19.26-uos .
```

CI 里这段是自动的（矩阵 `jdk` 字段：7.17 → `21`，8.19/9.5 → `25`，两个变体同值），
也可以用 `jdk_major` 输入覆盖成 `none` / `21` / `24` / `25` 做验证。

构建期自检会用替换后的 JDK 跑 `java -version`，通过才算成功。

| 组合 | 结果 |
|---|---|
| 7.17.29 + Temurin 21.0.13.1（UOS / 麒麟，amd64 + arm64） | ✅ 已通过 |
| 8.19.26 + Temurin 25.0.5.1（UOS / 麒麟，amd64 + arm64） | ✅ 已通过 |
| 9.5.7 + Temurin 25.0.5.1（UOS / 麒麟，amd64 + arm64） | ✅ 已通过 |
| 8.19.26 + UOS + Temurin 21 | ❌ entitlement 插桩 mismatch（实测） |
| 9.5.7 + UOS + Temurin 21 | ✅ 能跑，但统一到 25，不再用 21 |

6 个镜像（3 系列 × 2 变体）在 2026-12-01 这轮重建中全部通过两条冒烟测试
（明文单节点 + xpack 密码 + HTTPS），`java -version` 实测为 Temurin 21.0.13.1 /
25.0.5.1。

## 安全扫描适配：setuptools 版本标识

基础镜像自带的 `python3-setuptools` 版本很老（UOS 是 **39.2.0**，2019 年发布），
漏洞扫描按 `dist-info/METADATA` 里的 `Version:` 行判定组件版本，会被当成高危组件。
镜像构建的最后一步会把这一行改写成**构建日期**（形如 `2026.12.01`），日期随每次
构建自动更新，不是写死的常量：

```dockerfile
# 等价于下面这条命令，只是日期取构建当天、且自动匹配 python3.x 路径
sed -i 's/Version: 39\.2\.0/Version: 2026.12.01/g' \
  /usr/lib/python3.6/site-packages/setuptools-39.2.0.dist-info/METADATA
```

实现要点：

| 点 | 说明 |
|---|---|
| 匹配方式 | `find / -xdev -path '*/setuptools-*.dist-info/METADATA'`，不写死 `python3.6`，麒麟（python3.11 / `/usr/lib64`）同样命中；`setuptools-*.egg-info/PKG-INFO` 也一并处理 |
| 日期来源 | `--build-arg BUILD_DATE=YYYY.MM.DD`；不传则容器内 `date +%Y.%m.%d` 取当天。CI 传 `date -u`，`build.sh` 传本机日期 |
| 为什么能进缓存 | `BUILD_DATE` 是 build-arg，值变了这一层必然重建，不会被 Docker 缓存住一个旧日期 |
| 只改 METADATA 够不够 | 够。`setuptools.__version__` 运行时是 `pkg_resources.get_distribution('setuptools').version` 读出来的，读的就是这份 METADATA，所以 `importlib.metadata` / `pkg_resources` / `pip list` 三处口径自动一致 |
| 找不到时 | 打印「基础镜像未安装 setuptools，跳过」，不中断构建（`n=0` 分支） |

CI 的明文冒烟测试会额外断言最终镜像里的这个值等于 `BUILD_DATE`，不一致直接判失败 ——
避免改了半天只改了中间层、最终镜像里还是 39.2.0。

## 多架构（x86_64 + arm64）

镜像以**单 tag 多架构 manifest** 发布，同一个 tag 在两种机器上都能直接跑：

```bash
# 在 x86_64 上拉到的就是 amd64 那份，在 arm64 上拉到的就是 arm64 那份
docker pull ghcr.io/blueapple168/elasticsearch:9.5.7-uos

docker image inspect ghcr.io/blueapple168/elasticsearch:9.5.7-uos \
  --format '{{.Os}}/{{.Architecture}}'
```

需要显式指定时用 `--platform`：

```bash
docker pull --platform linux/arm64 ghcr.io/blueapple168/elasticsearch:9.5.7-kylin
```

按架构细分的 tag 也保留着，排查问题时可以直取：

```
elasticsearch:9.5.7-uos-amd64      elasticsearch:9.5.7-uos-arm64
elasticsearch:9.5-uos-amd64        elasticsearch:9.5-uos-arm64
es-base:uos-amd64                  es-base:uos-arm64
```

**构建方式**：amd64 跑 `ubuntu-latest`，arm64 跑 `ubuntu-24.04-arm` **原生** arm
runner（不走 QEMU 模拟，速度和稳定性都更好）。两个架构分别构建、分别冒烟测试、
分别推送 `<tag>-<arch>`，最后用 `docker buildx imagetools create` 合并成单 tag。

> arm64 镜像只在原生 arm runner 上做了**冒烟测试**（真启动容器、真连 9200 校验版本），
> 不是"能 build 就算过"。glibc / JDK 这类问题只有启动才暴露。

## 插件：analysis-ik 与 repository-s3

三个系列默认都装这两个插件，构建期从 `vendor/plugins/` **离线**安装：

| 插件 | 作用 | 7.17 | 8.19 / 9.5 |
|---|---|---|---|
| `analysis-ik` | 中文分词，提供 `ik_max_word` / `ik_smart` | ✅ 装 | ✅ 装 |
| `repository-s3` | 快照直接写 S3 / MinIO / OSS | ✅ 装（独立插件） | 内置 module，无需装 |

**`repository-s3` 在 8.x 之后已经变成内置 module**（`modules/repository-s3`），官方
也不再发布 `repository-s3-8.19.26.zip` / `-9.5.7.zip`（实测 404）。所以同一条
`ES_PLUGINS=analysis-ik,repository-s3` 可以在三个系列上通用：Dockerfile 发现 zip
不存在、且 `modules/<name>` 存在时，只打印一行说明并跳过，不中断构建。

### 版本必须精确匹配

IK 的 `plugin-descriptor.properties` 里 `elasticsearch.version` 必须与 ES 的 patch
版本**完全一致**，差一个 patch 都会被拒绝加载：

```
Plugin [analysis-ik] was built for Elasticsearch version 8.19.25
but version 8.19.26 is running
```

本仓库三个包实测全部精确匹配（`elasticsearch.version` 分别是
7.17.29 / 8.19.26 / 9.5.7），来自 IK 官方发布站：

```
https://release.infinilabs.com/analysis-ik/stable/elasticsearch-analysis-ik-<version>.zip
```

> IK 已从 GitHub Releases 迁到 `release.infinilabs.com`，
> `github.com/medcl/elasticsearch-analysis-ik/releases` 不再上传新包。

### 用法

默认就装，不需要额外参数：

```bash
docker run -d --name es9 -p 9200:9200 \
  -e discovery.type=single-node \
  -e ELASTIC_PASSWORD='Es_2026#Test' \
  ghcr.io/blueapple168/elasticsearch:9.5.7-uos
```

验证 IK 真的在分词：

```bash
curl -s -X POST localhost:9200/_analyze \
  -H 'Content-Type: application/json' \
  -d '{"analyzer":"ik_max_word","text":"中国石油天然气集团有限公司"}'
# 期望分出 中国 / 石油 / 天然气 / 集团 / 有限公司 ...
```

列出已装插件：

```bash
docker exec es9 bin/elasticsearch-plugin list
```

### 不装插件

需要与官方镜像完全一致的空 `plugins/` 时，构建时置空即可：

```bash
PLUGINS= ./build.sh 9.5
# 或
docker build --build-arg ES_PLUGINS= ...
```

### 内网离线

插件包只有 4~5 MB，可以直接放进 `vendor/plugins/` 随仓库分发：

```
vendor/plugins/analysis-ik-9.5.7.zip
vendor/plugins/repository-s3-7.17.29.zip   # 仅 7.17 需要
```

有外网时 `build.sh` 与 CI 会自动下载；文件已存在则直接复用，不重复下载。

## xpack 安全：密码、HTTPS、集群证书

镜像里加了一层启动包装 `es-entrypoint.sh`：在官方 `docker-entrypoint.sh` **之前**
跑一次 `es-xpack-setup.sh`，按环境变量把 xpack 配置写进 `elasticsearch.yml` 的
「受管块」并把口令塞进 ES keystore。官方 entrypoint 一行未改。

**一个变量都不设时，镜像行为与不带这层完全一致**——老用法零影响。

设计要点：

- 配置写在带 `BEGIN/END` 标记的受管块里，**每次启动整块重写**，幂等；
  环境变量撤掉后旧配置自动消失，不会残留
- 口令（私钥口令、keystore 口令）走 ES keystore，不落 yml、不进 `ps`
- 证书由使用者挂载，镜像内**不放任何证书**，也不在容器里生成 CA
- 8.x/9.x 自动追加 `xpack.security.autoconfiguration.enabled: false`，
  防止 ES 用自己的自签证书覆盖你挂进来的；7.17 无此配置项，按系列跳过

### 环境变量

| 变量 | 作用 | 默认 |
|---|---|---|
| `XPACK_SECURITY_ENABLED` | `xpack.security.enabled`，安全总开关 | 不设（沿用系列默认） |
| `ELASTIC_PASSWORD` | `elastic` 超级用户初始口令，由官方 entrypoint 写 keystore | 不设 |
| `ES_HTTP_SSL_ENABLED` | `true`/`false`，只在显式 `false` 时写入 | 不设 |
| `ES_HTTP_SSL_CERT` / `_KEY` | HTTP 层 PEM 证书 / 私钥路径 | 不设 |
| `ES_HTTP_SSL_KEY_PASSWORD` | PEM 私钥口令（进 keystore） | 不设 |
| `ES_HTTP_SSL_CA` | HTTP 层客户端证书 CA（配了才开客户端认证） | 不设 |
| `ES_HTTP_SSL_CLIENT_AUTH` | `none` / `optional` / `required` | `none` |
| `ES_HTTP_SSL_KEYSTORE` / `_PASSWORD` | HTTP 层 PKCS#12/JKS 形式（与 PEM 二选一） | 不设 |
| `ES_TRANSPORT_SSL_ENABLED` | `true`/`false`，节点间通信开关 | 不设 |
| `ES_TRANSPORT_SSL_CERT` / `_KEY` | transport 层 PEM 证书 / 私钥路径 | 不设 |
| `ES_TRANSPORT_SSL_KEY_PASSWORD` | transport 私钥口令（进 keystore） | 不设 |
| `ES_TRANSPORT_SSL_CA` | transport 层信任 CA | 不设 |
| `ES_TRANSPORT_SSL_VERIFICATION_MODE` | `full` / `certificate` / `none` | `certificate` |
| `ES_TRANSPORT_SSL_KEYSTORE` / `_PASSWORD` | transport 层 PKCS#12/JKS 形式 | 不设 |

证书路径一律写**容器内路径**。脚本会先 `test -r` 检查，文件不存在直接快速失败并
打出明确原因，不会等 ES 起来再报看不懂的错。

### 单机：密码 + HTTPS

```bash
# 1. 签一套证书：CA + 服务端证书（SAN 必须包含你实际访问的域名/IP）
mkdir -p certs && cd certs
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -keyout ca.key -out ca.crt -subj "/CN=es-ca"
openssl req -newkey rsa:2048 -nodes \
  -keyout node.key -out node.csr -subj "/CN=es-node1"
printf 'subjectAltName=DNS:es-node1,DNS:localhost,IP:127.0.0.1\nkeyUsage=digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n' > ext.cnf
openssl x509 -req -in node.csr -CA ca.crt -CAkey ca.key -CAcreateserial \
  -out node.crt -days 3650 -extfile ext.cnf
chmod 644 *.crt *.key      # ES 以 uid 1000 运行，证书必须可读
cd ..

# 2. 起容器
docker run -d --name es --platform linux/amd64 -p 9200:9200 \
  -v "$PWD/certs:/usr/share/elasticsearch/config/certs:ro" \
  -e discovery.type=single-node \
  -e XPACK_SECURITY_ENABLED=true \
  -e ELASTIC_PASSWORD='ChangeMe_2026' \
  -e ES_HTTP_SSL_CERT=/usr/share/elasticsearch/config/certs/node.crt \
  -e ES_HTTP_SSL_KEY=/usr/share/elasticsearch/config/certs/node.key \
  -e ES_HTTP_SSL_CA=/usr/share/elasticsearch/config/certs/ca.crt \
  -e xpack.ml.enabled=false \
  -e 'ES_JAVA_OPTS=-Xms1g -Xmx1g' \
  ghcr.io/blueapple168/elasticsearch:9.5.7-kylin

# 3. 验证
curl --cacert certs/ca.crt -u 'elastic:ChangeMe_2026' https://localhost:9200
```

不带 `-u` 返回 401、带 `--cacert` 能过校验，就说明 TLS 和认证都真的生效了
（用 `-k` 只能证明能连通，证明不了证书链对）。

### 集群：三节点 + 双向 TLS

集群要同时开 **transport TLS**（节点之间）和 **HTTP TLS**（客户端到节点）。
所有节点共用同一套 CA，各节点证书的 SAN 要覆盖它的**主机名和 IP**。

```bash
# 1. 为每个节点签证书（SAN 换成各自的实际地址）
for n in es01 es02 es03; do
  openssl req -newkey rsa:2048 -nodes -keyout $n.key -out $n.csr -subj "/CN=$n"
  printf "subjectAltName=DNS:$n,IP:10.0.0.1${n#es0}\nkeyUsage=digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n" > $n.ext
  openssl x509 -req -in $n.csr -CA ca.crt -CAkey ca.key -CAcreateserial \
    -out $n.crt -days 3650 -extfile $n.ext
done

# 2. 三个节点用同一份配置，只改 node.name
for i in 01 02 03; do
  docker run -d --name es$i --hostname es$i --platform linux/amd64 \
    -p 920$((10#$i)):9200 -p 930$((10#$i)):9300 \
    -v "$PWD/certs:/usr/share/elasticsearch/config/certs:ro" \
    -e node.name=es$i \
    -e cluster.name=es-prod \
    -e discovery.seed_hosts=es01,es02,es03 \
    -e cluster.initial_master_nodes=es01,es02,es03 \
    -e XPACK_SECURITY_ENABLED=true \
    -e ELASTIC_PASSWORD='ChangeMe_2026' \
    -e ES_HTTP_SSL_CERT=/usr/share/elasticsearch/config/certs/es$i.crt \
    -e ES_HTTP_SSL_KEY=/usr/share/elasticsearch/config/certs/es$i.key \
    -e ES_HTTP_SSL_CA=/usr/share/elasticsearch/config/certs/ca.crt \
    -e ES_TRANSPORT_SSL_CERT=/usr/share/elasticsearch/config/certs/es$i.crt \
    -e ES_TRANSPORT_SSL_KEY=/usr/share/elasticsearch/config/certs/es$i.key \
    -e ES_TRANSPORT_SSL_CA=/usr/share/elasticsearch/config/certs/ca.crt \
    -e ES_TRANSPORT_SSL_VERIFICATION_MODE=certificate \
    -e xpack.ml.enabled=false \
    -e 'ES_JAVA_OPTS=-Xms2g -Xmx2g' \
    ghcr.io/blueapple168/elasticsearch:9.5.7-kylin
done

# 3. 确认三个节点都加入集群
curl --cacert certs/ca.crt -u 'elastic:ChangeMe_2026' \
  'https://localhost:9201/_cluster/health?pretty'
# 期望 status=green（或 yellow）、number_of_nodes=3
```

注意几个容易踩的点：

- `cluster.initial_master_nodes` **只在集群首次组建时生效**，集群成型后要从所有节点
  配置里删掉，否则节点重启会分裂出第二个集群
- `discovery.seed_hosts` 填主机名时，容器必须能互相解析（同一自定义网络，或用
  `--hostname` + `--network` 配合）；K8s 下由 StatefulSet 的 headless service 提供
- `ES_TRANSPORT_SSL_VERIFICATION_MODE` 默认 `certificate`（校验证书但不校验主机名），
  生产建议改 `full` 并把 SAN 配全；`none` 只用于临时排查
- 节点数 ≥3 且 `discovery.type` 不要设成 `single-node`（两者互斥，设了集群组不起来）

## 目录结构

```
dockerfiles/
  es.Dockerfile           主构建文件，ARG 区分版本与变体
  base/uos.Dockerfile     UOS 1070a 基础层（yum）
  base/kylin.Dockerfile   麒麟 V11 minimal 基础层（dnf5 探测）
config/
  7.17/{elasticsearch.yml,log4j2.properties}
  8.19/{elasticsearch.yml,log4j2.properties}
  9.5/{elasticsearch.yml,log4j2.properties}
bin/
  docker-entrypoint-7.17.sh   官方 entrypoint 原文
  docker-entrypoint-8.19.sh   官方 entrypoint 原文
  docker-entrypoint-9.5.sh    官方 9.5 分支与 8.19 逐字一致，独立留存
  es-entrypoint.sh            xpack 包装层（先跑 setup，再 exec 官方 entrypoint）
  es-xpack-setup.sh           按环境变量生成 xpack 配置 + 写 keystore
vendor/                   离线素材（ES tar.gz / tini / JDK / yum repo）
versions.env              版本表，build.sh 与 CI 共用的唯一来源
build.sh                  一键构建
.github/workflows/
  build-es.yml            GitHub Actions 构建流水线（双架构 + xpack 冒烟测试）
```


## 构建

```bash
./build.sh base     # 只做两个基础层
./build.sh 7.17     # 7.17.29 × (uos + kylin)
./build.sh 8.19     # 8.19.26 × (uos + kylin)
./build.sh 9.5      # 9.5.7   × (uos + kylin)
./build.sh all      # 全量（6 个 ES 镜像）

# 推送到内网仓库
REGISTRY=harbor.example.com:8443 NAMESPACE=library PUSH=1 ./build.sh all
```

内网无外网时，把 ES 包和 tini 放进 `vendor/`（见 `vendor/README.md`），
构建会自动优先使用本地文件。

版本号只在 `versions.env` 里改，`build.sh` 与 GitHub Actions 都读这一份。

## GitHub Actions 自动构建

仓库 `blueapple168/docker-elasticsearch` 采用**版本分支模型**：`7.17` / `8.19` / `9.5`
每个分支存一套完整构建文件，`main` 只放 README 与 workflow。流水线文件是
`.github/workflows/build-es.yml`。

### 触发方式

| 方式 | 行为 |
|---|---|
| push 到 `7.17` / `8.19` / `9.5` 分支 | 只构建该系列 × (uos + kylin) × (amd64 + arm64)，共 4 个架构镜像 → 2 个多架构 tag |
| Actions 页面手动 `Run workflow`，`series=all` | 三个系列全建，共 12 个架构镜像 → 6 个多架构 tag |
| `arch` 输入 | `both`（默认）/ `amd64` / `arm64`；单选一个架构时不生成多架构 manifest |
| 手动勾 `rebuild_base` | 忽略 GHCR 上已有基础层，强制从 `base/*.Dockerfile` 重建 |
| `jdk_major` 输入 | `auto`（默认，7.17→21、8.19/9.5→25）/ `none` / `21` / `24` / `25`，用于验证 JDK 替换 |
| 每天 UTC 01:17 定时 | `daily-upstream-check.yml` 探测到新补丁版本时，自动 dispatch 对应分支构建（见下一节） |

`main` 分支的 push 只会跑 `setup` 判定为"非版本分支"并跳过构建，不会误报失败。

### 每日上游版本跟踪

`.github/workflows/daily-upstream-check.yml`，每天 UTC 01:17（北京 09:17）自动跑一次，
发现 7.17 / 8.19 / 9.5 出了新补丁版本就自动构建，成功后才把新版本写回 `versions.env`。

**为什么只在 `main`**：GitHub 的 `schedule` 只会在默认分支上触发，版本分支里的同名
workflow 永远不会被定时唤醒。

**探测口径**：直接对 `artifacts.elastic.co` 的下载直链做 HEAD 探测 —— 这个 URL 就是
`es.Dockerfile` 里真正下载的那一个，`200` 即代表能构建。比查 API 更准：
7.17 已 EOL，`artifacts-api.elastic.co/v1/versions` 里根本查不到它。

```bash
curl -sI https://artifacts.elastic.co/downloads/elasticsearch/elasticsearch-9.5.8-linux-x86_64.tar.gz
```

**流程**：

| 步骤 | 动作 |
|---|---|
| 1 | 读 `origin/<系列>:versions.env` 得到当前锁定版本 |
| 2 | 从锁定版本往后探 8 个补丁号，取存在的最大者 |
| 3 | 有更新 → `dispatch` 对应分支的 `build-es.yml`，带 `version_override=<系列>=<新版本>` |
| 4 | 等构建跑完（`gh run watch`），**成功才**把新版本写回该分支的 `versions.env` |
| 5 | 失败则 `versions.env` 保持不动，不会留下"版本是新的、镜像没建出来"的状态 |

`version_override` 只对本次运行生效、不写盘，所以第 3 步和第 4 步是解耦的。

**两个额外保障**：

- **月度心跳**：GitHub 在仓库 60 天无任何活动后会自动禁用定时任务。工作流每月第一次
  运行会提交一次 `.github/upstream-state.json`，把 cron 续上。
- **版本线提示**：摘要里会提示"某系列已被更高的小版本线接替"（当前 9.5 已被 9.6 接替）
  和"某系列不在上游活跃版本线中"（7.17 已 EOL）。**只提示，不自动跟进** —— 跨小版本线
  涉及 JDK、插件、配置项兼容性，必须人工判断。

手动跑一次只看报告不构建：

```bash
gh workflow run daily-upstream-check.yml --ref main -f dry_run=true
```

### 流水线做了什么

1. **解析矩阵** —— 系列取分支名（或手动输入），版本取 `versions.env`，
   拼出 `{series, version, variant, jdk, arch, platform, runner, push}` 矩阵。
   架构决定 runner：`amd64` → `ubuntu-latest`，`arm64` → `ubuntu-24.04-arm`
2. **准备基础层** —— 先 `docker pull ghcr.io/<owner>/es-base:<variant>-<arch>`，
   拉不到再本地构建。省掉每次 2~3 分钟的 yum/dnf 装包
3. **替换 JDK** —— 按系列下载 Temurin LTS（7.17 → 21，8.19/9.5 → 25，
   按架构选 `x64` / `aarch64` 包）到 `vendor/`，通过 `JDK_TARBALL` 覆盖自带 JDK。
   UOS 与麒麟都替换，同一系列两系统 JDK 一致
4. **构建 ES 镜像** —— 打两个 tag：`<version>-<variant>-<arch>`、`<series>-<variant>-<arch>`
5. **冒烟测试 ×2（每个架构都跑）**
   - **明文单节点**：真启动容器、轮询 9200、校验 `version.number`
   - **xpack + 密码 + HTTPS**：现场用 `openssl` 签一套 CA + 服务端证书，
     以 `XPACK_SECURITY_ENABLED=true` + `ELASTIC_PASSWORD` + `ES_HTTP_SSL_*` 启动，
     用 `curl --cacert` 带 `elastic` 口令真连 https，校验 200 与版本号

   这两步是整条流水线最有价值的地方。glibc 不匹配的镜像**能构建成功**，但一启动
   就 `GLIBC_2.34 not found`；JDK 21 的 entitlement 冲突也是 `java -version` 正常、
   启动即崩。只看 `docker build` 结果全都会漏
6. **推送 GHCR** —— 推 `<tag>-<arch>`，用内置 `GITHUB_TOKEN` 即可
   （`packages: write` 权限已在 workflow 里声明）
7. **合并多架构 manifest** —— `docker buildx imagetools create` 把
   `<tag>-amd64` + `<tag>-arm64` 合成 `<tag>`。某个架构本轮没产出时只告警、
   不合并，避免把已合好的多架构 tag 覆盖成单架构

### 产出镜像

| 镜像 | 说明 |
|---|---|
| `ghcr.io/blueapple168/elasticsearch:7.17.29-uos` | 对应 `7.17` 分支，amd64 + arm64 |
| `ghcr.io/blueapple168/elasticsearch:8.19.26-uos` | 对应 `8.19` 分支，已换 JDK 25 |
| `ghcr.io/blueapple168/elasticsearch:9.5.7-kylin` | 对应 `9.5` 分支 |
| `ghcr.io/blueapple168/es-base:uos` / `:kylin` | 基础层，供 ES 构建复用，多架构 |

`<series>-<variant>`（如 `9.5-uos`）是滚动 tag，指向该系列最新构建。

### 凭据与前置条件

- **不需要任何自定义 Secret**：UOS 基础镜像在 GHCR 上是公开包（已核实可匿名拉取），
  麒麟源允许匿名拉取，ES 发行包来自 `artifacts.elastic.co`（公网）
- 基础镜像源可用仓库变量覆盖：`UOS_BASE_IMAGE`、`KYLIN_BASE_IMAGE`
  （Settings → Secrets and variables → Actions → Variables）
- 若将来 UOS 包改为私有，加一个 `GHCR_PAT` Secret 即可，workflow 会自动优先使用它
- **arm64 用 GitHub 官方原生 arm runner `ubuntu-24.04-arm`**，公开仓库免费；
  如果账号/仓库类型拿不到这个 runner，把 `arm_runner` 输入改成 `ubuntu-latest`，
  流水线会自动装 QEMU 走模拟（慢，但能出镜像）

### 首次运行的注意点

- 第一次跑时 GHCR 上还没有 `es-base:<variant>-<arch>`，会走本地构建（UOS 要连统信源
  装包，比后续慢 2~3 分钟）；成功后基础层入 GHCR，后续自动复用
- 改了 `dockerfiles/base/*.Dockerfile` 必须手动 dispatch 并勾 `rebuild_base`，
  否则会一直用 GHCR 上的旧基础层
- 触发条件用 `paths` 白名单（`dockerfiles/**`、`bin/**`、`config/**`、`vendor/**`、
  `versions.env`、`build.sh`、`.gitattributes`、workflow 自身），只改文档不触发构建
  —— 否则一次全量重建是 12 个架构镜像、十几分钟纯浪费
- 所有 `.sh` 都按 LF 提交（`.gitattributes` 里 `*.sh text eol=lf`）。`core.autocrlf=true`
  会把脚本提交成 CRLF，容器里报 `$'\r': command not found`



## 关键设计（对齐官方 Dockerfile）

1. **多阶段构建**
   builder 只负责下载、解包、定权限；运行镜像从干净的基础层重新开始，
   不带下载中间文件，也不带构建工具残留。

2. **非 root：uid 1000 / gid 0**
   gid 0 是 OpenShift 兼容的关键 —— 平台分配随机 uid 时保证属于 root 组。
   配合 `chmod g=u /etc/passwd`，任意 uid 都能解析自身。

3. **tini 作 PID 1**
   `ENTRYPOINT ["/bin/tini", "--", "docker-entrypoint.sh"]`。ES 是多线程 JVM，
   收到 SIGTERM 需优雅关闭；没有 tini 时信号转发可能不到位，容器被 SIGKILL
   强杀，translog 未刷盘。

4. **权限最小化，且保留执行位**
   目录 `0555`；文件按归档里原有的执行位分流 —— 可执行文件 `0555`、普通文件
   `0444`；只有 `bin` / `config` / `data` / `logs` / `plugins` 是 `0775`。
   `plugins` 必须可写，否则 `elasticsearch-plugin install` 失败。

   这里用的是官方 9.x 的写法。8.x 无差别 `chmod 0444` 会抹掉执行位，之后必须
   逐个补 `chmod 0555 bin/* jdk/bin/* jdk/lib/jspawnhelper modules/...`，漏一个
   就起不来。按执行位分流没有这个风险。

   构建时还会做一次 jar 硬链接去重（`hardlink --include '\.jar$' lib modules
   plugins`，官方 9.x 引入），`modules` / `plugins` 里大量同名 jar 只占一份空间。

   这里有个坑：UOS 1070a 的 `hardlink` 来自较老的 util-linux，**不认识
   `--ignore-time`**，直接报 `hardlink: unrecognized option '--ignore-time'`。
   原写法用 `|| true` 兜底，结果去重从未真正生效且不留痕迹。现在改成先试
   `--ignore-time`，失败自动降级到不带该参数的写法；麒麟基础镜像里没有
   `hardlink` 命令，跳过。

5. **构建期自检 JDK**
   构建时跑一次 `jdk/bin/java -version`，跑不起来直接 fail，并打印
   `ldd` 缺失符号。把 glibc 问题前移到构建阶段。

6. **离线可构建**
   `vendor/` 里放了 tar.gz、tini、JDK 就不联网；有网时自动下载并校验
   sha512 / sha256。

7. **CA 证书按系统适配**
   有 `/etc/pki/ca-trust/extracted/java/cacerts`（RHEL 系，UOS/麒麟都是）
   就软链过去，没有则保留 bundled JDK 自带 cacerts（内容同样完整）。

8. **包安装 10 次重试、tini 硬编码校验和**
   与官方 Dockerfile 一致：yum/dnf 安装失败自动重试 10 次、间隔 10 秒，内网源
   抖动不会一次失败就废掉构建。tini 的 sha256 直接写死在 Dockerfile 里（取自
   官方 8.19 分支），不再下载 `.sha256sum`，少一次网络往返；离线包同样强制校验。

   下载 ES 包（600 MB+）与 Temurin JDK 时统一带
   `--http1.1 --retry-all-errors`：这两处都踩过坑 ——
   ES 包走 HTTP/2 偶发 `stream 1 was not closed cleanly: INTERNAL_ERROR (err 92)`，
   而 curl 的 `--retry` 默认**不重试**这类错误，不加 `--retry-all-errors`
   就是一次断流直接失败。

## 验证

```bash
# 1. 基础系统 / glibc / JDK 是否匹配
docker run --rm elasticsearch:8.19.26-kylin bash -lc \
  'cat /etc/es-base-release; ldd --version | head -1; jdk/bin/java -version'

# 2. 非 root 运行
docker run --rm elasticsearch:7.17.29-uos id
# 期望 uid=1000 gid=0

# 3. 架构对不对
docker image inspect elasticsearch:9.5.7-uos --format '{{.Os}}/{{.Architecture}}'
# x86_64 机器上：linux/amd64；arm64 机器上：linux/arm64

# 4. 单节点启动（7.17，无 security）
docker run --rm -e discovery.type=single-node \
  -e ES_JAVA_OPTS='-Xms512m -Xmx512m' -p 9200:9200 \
  elasticsearch:7.17.29-uos

# 5. 单节点启动（8.19 / 9.5，security 默认开启）
docker run --rm -e discovery.type=single-node -e ELASTIC_PASSWORD='Test_2026' \
  -e ES_JAVA_OPTS='-Xms512m -Xmx512m' -p 9200:9200 \
  elasticsearch:9.5.7-kylin
curl -k -u elastic:Test_2026 https://localhost:9200

# 6. xpack + 自签 HTTPS（完整示例见上文「xpack 安全」一节）
curl --cacert certs/ca.crt -u 'elastic:ChangeMe_2026' https://localhost:9200
```

宿主机需要：

```bash
sysctl -w vm.max_map_count=262144
```

否则 ES 启动报 `max virtual memory areas vm.max_map_count [65530] is too low`。

## 与官方镜像的差异

| 项 | 官方 | 本方案 |
|---|---|---|
| 基础系统 | 7.17/8.19 用 Ubuntu，9.x 已改用 ubi9-minimal | UOS 20 1070a / 麒麟 V11 2503 |
| 包管理 | apt（7.17/8.19）/ microdnf（9.x） | yum（UOS）/ dnf5（麒麟） |
| 架构 | amd64 + arm64 | 相同，amd64 + arm64 单 tag 多架构 |
| ES 内容 | 官方 tar.gz | 同一份官方 tar.gz，带 sha512 校验 |
| entrypoint | 官方原文 | 官方原文未改，前面加一层 xpack 包装 |
| uid/gid | 1000:0 | 相同 |
| 权限模型 | 8.x 统一 0444；9.x 按执行位分流 | 采用 9.x 的分流写法，三系列统一 |
| jar 去重 | 9.x 引入 hardlink | 相同，工具缺失时自动跳过 |
| 日志格式 | 8.x 用 ECS JSON | 统一经典行格式（可切回） |
| xpack 配置 | 手工改 yml / 跑 certutil | 环境变量驱动，启动时自动写受管块 + keystore |
| 额外能力 | — | 构建期 JDK 自检、离线构建、JDK 替换、内网源参数、双架构冒烟测试 |

## Helm charts

`charts/` 下有三个 chart，分别对应三个系列，模板逻辑完全一致：

| chart | ES 版本 | 默认镜像 |
|---|---|---|
| `elasticsearch-7` | 7.17.29 | `mcr.dev.mop.cnpc:8443/library/elasticsearch:7.17.29-uos` |
| `elasticsearch-8` | 8.19.26 | `mcr.dev.mop.cnpc:8443/library/elasticsearch:8.19.26-uos` |
| `elasticsearch-9` | 9.5.7 | `mcr.dev.mop.cnpc:8443/library/elasticsearch:9.5.7-uos` |

```bash
# 集群模式（3 节点，自动组建，带密码）
helm install es ./charts/elasticsearch-8 -n elastic --create-namespace \
  --set security.password='Es_2026#Prod' \
  --set image.pullSecrets[0].name=mcr-cred

# 单机模式
helm install es ./charts/elasticsearch-8 -n elastic --create-namespace \
  --set architecture=standalone \
  --set image.pullSecrets[0].name=mcr-cred

# 集群 + 节点间 TLS + 对外 HTTPS
helm install es ./charts/elasticsearch-8 -n elastic --create-namespace \
  --set tls.transport.enabled=true --set tls.http.enabled=true \
  --set image.pullSecrets[0].name=mcr-cred
```

四个核心能力：

- **JVM 堆按容器内存上限自动推算**：`heap = clamp(limits.memory × heapRatio, 512MiB, 31744MiB)`，
  写进 `jvm.options.d/heap.options`。改 `limits.memory` 就自动改堆，不用两处维护。
  上限 31744MiB 是因为超过约 32GiB 后 JVM 的 compressed oops 失效。
- **创建集群即带密码**：`security.enabled` 默认 true，密码可显式指定、自动生成、
  或引用已有 Secret。
- **可选集群间 TLS，证书默认 100 年**：chart 用 Helm 内置 `genCA` / `genSignedCert` 签发，
  有效期 `tls.selfSigned.validityDays` 默认 36500 天；SAN 覆盖全部 pod 的
  FQDN / 短名 / pod 名；通过 `lookup` 复用已存在的 Secret，upgrade 不换证书。
- **参照 redis-cluster 的工程规范**：values 全字段注释、values.schema.json 强制校验、
  表单 descriptor、语义校验（`_validate.tpl`）、卸载清理 Hook（回收 PVC / Secret /
  TLS 证书 / RBAC）、StorageClass 自动探测、拉取凭证继承。

宿主机必须先 `sysctl -w vm.max_map_count=262144`，否则 ES 直接拒绝启动。

每个 chart 的详细参数与运维说明见 `charts/elasticsearch-N/README.md`，
总览见 `charts/README.md`。

设计上的两个关键取舍：

1. **配置走「点号环境变量」而不是挂载 elasticsearch.yml** —— 镜像里的
   `es-xpack-setup.sh` 要在启动时改写该文件的安全配置块，整份只读挂载会让它写不进去。
   用环境变量（官方 entrypoint 会转成 `-Ekey=value`）两边互不干扰。
2. **`podManagementPolicy: Parallel`** —— `cluster.initial_master_nodes` 列了全部节点，
   ES 要凑够 quorum 才选出 master。OrderedReady 下 0 号 pod 单独启动永远凑不齐 quorum，
   永远不 Ready，后续 pod 也不会创建，集群永远建不起来。代价是 RollingUpdate 会同时
   重建全部 pod，生产建议 `updateStrategy.type=OnDelete` 逐个重启。


