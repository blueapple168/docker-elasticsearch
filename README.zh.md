# Elasticsearch 信创镜像（UOS / 麒麟）

基于统信 UOS Server 20 与银河麒麟 V11 重建 Elasticsearch 7.17.x / 8.19.x 官方发行版
镜像。Dockerfile 逐条对齐 Elastic 官方构建逻辑，只把基础系统换成信创发行版，
不改变任何运行时语义。

**基础镜像与 redis 仓库完全一致**，保证同一套平台基线：

| 变体 | 基础镜像 | 包管理器 | glibc |
|---|---|---|---|
| `uos` | `ghcr.io/blueapple168/uos-server-20-1070a:latest` | yum | 2.28 |
| `kylin` | `cr.kylinos.cn/kylin/kylin-server-minimal:v11-2503` | dnf5 | 2.38 |

## 镜像清单

| 镜像 tag | 基础系统 | ES | bundled JDK | 可运行性 |
|---|---|---|---|---|
| `elasticsearch:7.17.29-uos` | UOS 20 1070a | 7.17.29 | 21 | ✅ 直接可用 |
| `elasticsearch:7.17.29-kylin` | 麒麟 V11 2503 | 7.17.29 | 21 | ✅ 直接可用 |
| `elasticsearch:8.19.26-uos` | UOS 20 1070a | 8.19.26 | 27 | ⚠️ 需换 JDK 25（不能用 21） |
| `elasticsearch:8.19.26-kylin` | 麒麟 V11 2503 | 8.19.26 | 27 | ✅ 直接可用 |
| `elasticsearch:9.5.7-uos` | UOS 20 1070a | 9.5.7 | 27 | ⚠️ 需换 JDK 25 |
| `elasticsearch:9.5.7-kylin` | 麒麟 V11 2503 | 9.5.7 | 27 | ✅ 直接可用 |

版本基线（2026-11-25 核对）：

- **7.17.29** —— 7.x 系列最新 patch（2025-06-18），7.x 已无后续更新
- **8.19.26** —— 8.x 最新（2026-11-19），修 CVE-2026-114938（Java4Shell）；8.x 官方 EOL 为 2027-07-15
- **9.5.7** —— 9.x 最新（2026-11-19），同一批修复 CVE-2026-114938

## ⚠️ 核心约束：JDK 27 与 glibc 2.28

这是本方案唯一的技术卡点，先看清楚再动手。

| 事实 | 数值 |
|---|---|
| ES 8.19.22 起 bundled JDK | 升到 **27** |
| ES 8.19.26 / 9.5.7 的 JDK | **27.0.1.1+4**（修 CVE-2026-114938 Java4Shell） |
| JDK 27 的 glibc 要求 | **>= 2.34** |
| UOS 1070a | glibc **2.28** → 不满足 |
| 麒麟 V11 2503 | glibc **2.38** → 满足 |
| ES 7.17.29 bundled JDK | 21，要求 glibc 2.28 → 两个系统都满足 |

在 UOS 上直接跑 8.19.26 或 9.5.7 会看到：

```
Error: dl failure on line 906
Error: failed /usr/share/elasticsearch/jdk/lib/server/libjvm.so,
       because /lib64/libc.so.6: version `GLIBC_2.34' not found
```

Dockerfile 里的构建期自检会把这种情况挡在构建阶段，不会等到 K8s 里
CrashLoopBackOff 才发现。

### 兜底：UOS + 8.19 / 9.5 换 Temurin 25

**不要用 JDK 21。** 8.19.26 自带 JDK 27 的 entitlement 插桩是按 JDK 版本分版本的
（`libs/entitlement` 是多版本 jar，有 `main23` 这类按 Java 版本分目录的类），
换成 JDK 21 后会踩到策略没覆盖的方法，容器一起来就死：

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

**用 Temurin 25**：实测 8.19.26 + Temurin 25 在 UOS（glibc 2.28）上构建、启动、
版本校验全部通过；9.5.7 同理。Temurin 的 x64 构建 glibc 基线低于 Elastic 自建
JDK 27，所以在 2.28 上跑得起来。

```bash
# 1. 下载 Temurin 25 放进 vendor/
#    https://github.com/adoptium/temurin25-binaries/releases
#    文件名示例：OpenJDK25U-jdk_x64_linux_hotspot_25.0.1_8.tar.gz
cp OpenJDK25U-jdk_x64_linux_hotspot_25.0.1_8.tar.gz vendor/

# 2. 构建时指定
docker build -f dockerfiles/es.Dockerfile \
  --build-arg BASE_IMAGE=es-base:uos \
  --build-arg ES_SERIES=8.19 \
  --build-arg ES_VERSION=8.19.26 \
  --build-arg JDK_TARBALL=OpenJDK25U-jdk_x64_linux_hotspot_25.0.1_8.tar.gz \
  -t elasticsearch:8.19.26-uos .

# 9.5 同理，只改 ES_SERIES / ES_VERSION
```

CI 里这段是自动的（矩阵里 uos + 8.19/9.5 的 `jdk` 字段为 `25`），也可以用
`jdk_major` 输入覆盖成 `none` / `21` / `24` / `25` 做验证。

构建期自检会用替换后的 JDK 跑 `java -version`，通过才算成功。

| 组合 | 结果 |
|---|---|
| 7.17.29 + UOS 自带 JDK 21 | ✅ 通过 |
| 7.17.29 + 麒麟自带 JDK 21 | ✅ 通过 |
| 8.19.26 + 麒麟自带 JDK 27 | ✅ 通过 |
| 8.19.26 + UOS + Temurin 25 | ✅ 通过 |
| 8.19.26 + UOS + Temurin 21 | ❌ entitlement 插桩 mismatch |
| 9.5.7 + 麒麟自带 JDK 27 | ✅ 通过 |
| 9.5.7 + UOS + Temurin 25 | ✅ 通过 |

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
vendor/                   离线素材（ES tar.gz / tini / JDK / yum repo）
versions.env              版本表，build.sh 与 CI 共用的唯一来源
build.sh                  一键构建
.github/workflows/
  build-es.yml            GitHub Actions 构建流水线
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
| push 到 `7.17` / `8.19` / `9.5` 分支 | 只构建该分支对应的系列 × (uos + kylin)，共 2 个镜像 |
| Actions 页面手动 `Run workflow`，`series=all` | 三个系列全建，共 6 个镜像 |
| 手动勾 `rebuild_base` | 忽略 GHCR 上已有基础层，强制从 `base/*.Dockerfile` 重建 |

`main` 分支的 push 只会跑 `setup` 判定为“非版本分支”并跳过构建，不会误报失败。

### 流水线做了什么

1. **解析矩阵** —— 系列取分支名（或手动输入），版本取 `versions.env`，
   拼出 `{series, version, variant, jdk, platform, push}` 矩阵
2. **准备基础层** —— 先 `docker pull ghcr.io/<owner>/es-base:<variant>`，
   拉不到再本地构建。省掉每次 2~3 分钟的 yum/dnf 装包
3. **按需替换 JDK** —— `uos + 8.19/9.5` 组合自动下载 Temurin 25 到 `vendor/`，
   通过 `JDK_TARBALL` 覆盖 bundled JDK 27
4. **构建 ES 镜像** —— 打两个 tag：`<version>-<variant>`、`<series>-<variant>`
5. **冒烟测试** —— 真启动容器、轮询 9200、校验 `version.number`。
   这一步是整条流水线最有价值的地方：glibc 不匹配的镜像**能构建成功**，
   但一启动就 `GLIBC_2.34 not found`，只看 build 结果会漏
6. **推送 GHCR** —— `ghcr.io/<owner>/elasticsearch:<tag>`，用内置 `GITHUB_TOKEN`
   即可，不需要额外 PAT（`packages: write` 权限已在 workflow 里声明）

### 产出镜像

| 镜像 | 说明 |
|---|---|
| `ghcr.io/blueapple168/elasticsearch:7.17.29-uos` | 对应 `7.17` 分支 |
| `ghcr.io/blueapple168/elasticsearch:8.19.26-uos` | 对应 `8.19` 分支，已换 JDK 25 |
| `ghcr.io/blueapple168/elasticsearch:9.5.7-kylin` | 对应 `9.5` 分支 |
| `ghcr.io/blueapple168/es-base:uos` / `:kylin` | 基础层，供 ES 构建复用 |

`<series>-<variant>`（如 `9.5-uos`）是滚动 tag，指向该系列最新构建。

### 凭据与前置条件

- **不需要任何自定义 Secret**：UOS 基础镜像在 GHCR 上是公开包（已核实可匿名拉取），
  麒麟源允许匿名拉取，ES 发行包来自 `artifacts.elastic.co`（公网）
- 基础镜像源可用仓库变量覆盖：`UOS_BASE_IMAGE`、`KYLIN_BASE_IMAGE`
  （Settings → Secrets and variables → Actions → Variables）
- 若将来 UOS 包改为私有，加一个 `GHCR_PAT` Secret 即可，workflow 会自动优先使用它
- 跨架构构建（`platform=linux/arm64`）会自动装 QEMU，tag 加 `-arm64` 后缀避免
  覆盖 amd64 同名 tag；两个基础镜像本身都是 amd64 + arm64 双架构

### 首次运行的注意点

- 第一次跑时 GHCR 上还没有 `es-base`，会走本地构建（UOS 要连统信源装包，
  比后续慢 2~3 分钟）；成功后基础层入 GHCR，后续自动复用
- 改了 `dockerfiles/base/*.Dockerfile` 必须手动 dispatch 并勾 `rebuild_base`，
  否则会一直用 GHCR 上的旧基础层
- `paths-ignore: ['**.md']` —— 只改文档不会触发构建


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
   plugins`，官方 9.x 引入），`modules` / `plugins` 里大量同名 jar 只占一份空间；
   基础镜像没有 `hardlink` 命令时自动跳过。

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

# 3. 单节点启动（7.17，无 security）
docker run --rm -e discovery.type=single-node \
  -e ES_JAVA_OPTS='-Xms512m -Xmx512m' -p 9200:9200 \
  elasticsearch:7.17.29-uos

# 4. 单节点启动（8.19 / 9.5，security 默认开启）
docker run --rm -e discovery.type=single-node -e ELASTIC_PASSWORD='Test_2026' \
  -e ES_JAVA_OPTS='-Xms512m -Xmx512m' -p 9200:9200 \
  elasticsearch:9.5.7-kylin
curl -k -u elastic:Test_2026 https://localhost:9200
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
| ES 内容 | 官方 tar.gz | 同一份官方 tar.gz，带 sha512 校验 |
| entrypoint | 官方原文 | 官方原文，未改动 |
| uid/gid | 1000:0 | 相同 |
| 权限模型 | 8.x 统一 0444；9.x 按执行位分流 | 采用 9.x 的分流写法，三系列统一 |
| jar 去重 | 9.x 引入 hardlink | 相同，工具缺失时自动跳过 |
| 日志格式 | 8.x 用 ECS JSON | 统一经典行格式（可切回） |
| 额外能力 | — | 构建期 JDK 自检、离线构建、JDK 替换、内网源参数 |

## 后续：Helm 模板

下一步做 `es-ha` chart，单机 / 集群双模式：

- `architecture: standalone | cluster`，一份 chart 两种形态
- 7.17 / 8.19 / 9.5 的差异用 `esVersion` 分支（8.x 与 9.x 都需要 security 与 TLS）
- 集群组建走 `cluster.initial_master_nodes` + headless service
- `vm.max_map_count` 用 initContainer 处理
- 8.x 证书用 `elasticsearch-certutil` 预生成后放 Secret
- 复用 redis / rabbitmq chart 的同一套规范：values.schema.json、
  values.descriptor.yaml、_validate.tpl、cleanup hook
