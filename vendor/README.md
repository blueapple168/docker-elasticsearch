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

## 3. 替换用 JDK（UOS + 8.19 / 9.5 必需）

UOS 1070a 是 glibc 2.28，跑不了 ES 8.19 和 9.5 自带的 JDK 27。需要放一份 JDK 21：

```
vendor/OpenJDK21U-jdk_x64_linux_hotspot_21.0.5_11.tar.gz
```

来源：<https://github.com/adoptium/temurin21-binaries/releases>

构建时通过 `--build-arg JDK_TARBALL=<上面的文件名>` 启用，脚本会替换
`/usr/share/elasticsearch/jdk` 整个目录。

麒麟 V11 是 glibc 2.38，自带 JDK 27 可以直接用，不需要这一步。
7.17.29 自带 JDK 21，两个系统都不需要替换。

## 4. 麒麟内网 yum repo（可选）

```
vendor/kylin-internal.repo
```

如果麒麟基础镜像自带的源在内网不可达，可以放一份内网 repo 文件。
当前 `base/kylin.Dockerfile` 默认使用镜像自带源。

## 为什么不用 git-lfs

这些是二进制大文件（ES 包约 600MB，JDK 约 190MB），不适合进版本库。建议放
对象存储或构建机的固定目录，构建时软链或复制到本目录。

本目录必须存在（Dockerfile 里有 `COPY vendor/`），所以保留了这个 README。

