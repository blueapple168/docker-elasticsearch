# vendor/ —— 离线构建素材

内网无外网时，把下面这些文件放进本目录，构建会自动优先使用，不再联网下载。

## 1. Elasticsearch 分发包（可选）

```
vendor/elasticsearch-7.17.29-linux-x86_64.tar.gz
vendor/elasticsearch-8.19.26-linux-x86_64.tar.gz
vendor/elasticsearch-9.5.7-linux-x86_64.tar.gz
```

ARM 环境把 `x86_64` 换成 `aarch64`。文件名必须与 `uname -m` 输出一致。

有外网时会自动从 `artifacts.elastic.co` 下载并校验 `.sha512`，不需要放这里。

## 2. tini（可选）

```
vendor/tini-amd64
vendor/tini-arm64
```

版本 0.19.0。有外网时会自动下载并校验 sha256。

## 3. 替换用 JDK（Temurin LTS，6 个镜像都要）

三个系列都替换镜像自带的 JDK，**两个变体（UOS / 麒麟）都要**，同一系列 JDK 一致：

| 系列 | 放这个包 | 覆盖掉 |
|---|---|---|
| 7.17.29 | `OpenJDK21U-jdk_x64_linux_hotspot_*.tar.gz` | 自带 22.0.2 |
| 8.19.26 | `OpenJDK25U-jdk_x64_linux_hotspot_*.tar.gz` | 自带 27 |
| 9.5.7 | `OpenJDK25U-jdk_x64_linux_hotspot_*.tar.gz` | 自带 27 |

```
vendor/OpenJDK21U-jdk_x64_linux_hotspot_21.0.5_11.tar.gz
vendor/OpenJDK25U-jdk_x64_linux_hotspot_25.0.1_8.tar.gz
```

来源：<https://github.com/adoptium/temurin21-binaries/releases>、
<https://github.com/adoptium/temurin25-binaries/releases>

构建时通过 `--build-arg JDK_TARBALL=<上面的文件名>` 启用，脚本会替换
`/usr/share/elasticsearch/jdk` 整个目录。`build.sh` 按系列自动挑（7.17 找 21，
8.19/9.5 找 25）并按架构选 `x64` / `aarch64`，不需要手动传。

> **8.19 必须用 25，不能用 21。** 8.19.26 换成 JDK 21 后镜像能构建成功、
> `java -version` 也正常，但一启动就抛 `NotEntitledException: ...
> CalendarDataProvider.<init>()` —— ES 的 entitlement 插桩按 JDK 版本分版本
> （`libs/entitlement` 是多版本 jar）。同一个 JDK 21 在 9.5.7 上却是正常的。
> 所以只能按系列分别定版本：7.17 → 21，8.19/9.5 → 25。

UOS 1070a 是 glibc 2.28，自带 JDK 27 要求 glibc ≥ 2.34，根本跑不起来；
麒麟 V11 是 glibc 2.38 本来能跑，但为了两个系统 JDK 完全一致也一起替换。

## 4. 麒麟内网 yum repo（可选）

```
vendor/kylin-internal.repo
```

如果麒麟基础镜像自带的源在内网不可达，可以放一份内网 repo 文件。
当前 `base/kylin.Dockerfile` 默认使用镜像自带源。

## 5. 插件包（可选，但内网强烈建议预置）

```
vendor/plugins/analysis-ik-7.17.29.zip
vendor/plugins/analysis-ik-8.19.26.zip
vendor/plugins/analysis-ik-9.5.7.zip
vendor/plugins/repository-s3-7.17.29.zip    # 只有 7.17 需要
```

文件名格式必须是 `<插件名>-<ES 版本>.zip`，Dockerfile 按这个规则去找。
通过 `--build-arg ES_PLUGINS=analysis-ik,repository-s3` 启用。

- **analysis-ik**：`https://release.infinilabs.com/analysis-ik/stable/elasticsearch-analysis-ik-<version>.zip`
  （每个约 4 MB，`plugin-descriptor.properties` 里的 `elasticsearch.version` 必须
  与 ES 版本**精确一致**，否则拒绝加载）
- **repository-s3**：`https://artifacts.elastic.co/downloads/elasticsearch-plugins/repository-s3/repository-s3-<version>.zip`
  （约 5 MB。**只有 7.17 有独立包**；8.19 / 9.5 已内置成 `modules/repository-s3`，
  官方不发布这两个系列的 zip，Dockerfile 会自动跳过）

有外网时 `build.sh` 与 CI 会自动下载到本目录，已存在则复用，不重复下载。

## 为什么不用 git-lfs

这些是二进制大文件（ES 包约 600MB，JDK 约 190MB），不适合进版本库。建议放
对象存储或构建机的固定目录，构建时软链或复制到本目录。

本目录必须存在（Dockerfile 里有 `COPY vendor/`），所以保留了这个 README。

