# Ubuntu 20.04 / 22.04 (x86_64) Nginx 多版本离线编译工具

GitHub 仓库：<https://github.com/One-Piecs/nginx-build>

本仓库包含在 Docker (`linux/amd64`) 容器中、复用 nginx.org 官方 Debian 打包配置分别为 **Ubuntu 20.04 (`focal`)** 与 **Ubuntu 22.04 (`jammy`)** `x86_64` (`amd64`) 编译任意指定 **Stable version (稳定版本)** 或 **Mainline version (主线版本)** Nginx `.deb` 安装包及第三方运行时依赖 `.deb` 包的构建脚本与 GitHub Actions 自动构建工作流。

## 自动定时检查与 GitHub Releases 下载

工作流文件：[`.github/workflows/check-and-build.yml`](.github/workflows/check-and-build.yml)

- **定时检查**：每日 `02:00 UTC`（北京时间 `10:00`）自动检测 `nginx.org` 最新的 **Stable version (稳定版本)** 与 **Mainline version (主线版本)**；若对应 `v<version>` Release 尚不存在，自动在原生 x86_64 runner 上完成双系统编译与无网络离线安装验证并发布。
  - **Stable version (稳定版本)**：发布为 **Latest Release**（正式版）
  - **Mainline version (主线版本)**：发布为 **Pre-release**（预发布版）
- **手动触发 (`workflow_dispatch`)**：支持在 GitHub Actions 页面手动指定 `version`（留空则自动检查双分支）、`ubuntu_versions`（默认 `20.04,22.04`）以及 `force`（是否强制重编覆盖已有 Release）。

从 [GitHub Releases](https://github.com/One-Piecs/nginx-build/releases) 下载对应版本的 `.tar.gz` 离线包即可直接部署（含主包、调试包与 `deps/*.deb` 全部第三方依赖）：

```bash
# Ubuntu 20.04 (focal) 示例（以 1.30.8 为例）
wget https://github.com/One-Piecs/nginx-build/releases/download/v1.30.8/nginx-1.30.8-ubuntu20.04-focal-amd64.tar.gz
tar -xzf nginx-1.30.8-ubuntu20.04-focal-amd64.tar.gz && cd ubuntu20.04-focal
sha256sum -c SHA256SUMS
sudo dpkg -i deps/*.deb nginx_1.30.8-*~focal_amd64.deb

# Ubuntu 22.04 (jammy) 示例（以 1.30.8 为例）
wget https://github.com/One-Piecs/nginx-build/releases/download/v1.30.8/nginx-1.30.8-ubuntu22.04-jammy-amd64.tar.gz
tar -xzf nginx-1.30.8-ubuntu22.04-jammy-amd64.tar.gz && cd ubuntu22.04-jammy
sha256sum -c SHA256SUMS
sudo dpkg -i deps/*.deb nginx_1.30.8-*~jammy_amd64.deb
```

## 本地构建用法（参数传参 & 在线列表选择）

```bash
chmod +x build.sh

# 1. 在线查看可用版本列表（明确区分 Stable version / Mainline version）
./build.sh --list
./build.sh --list --limit 5

# 2. 在线获取版本列表并交互式选择要编译的版本（终端直接运行 ./build.sh 默认也会进入此模式）
./build.sh --select
./build.sh --select 20.04

# 3. 通过命令行参数直接指定版本编译
./build.sh -v 1.30.8                     # 编译指定版本 (20.04 + 22.04)
./build.sh -v 1.30.8 20.04               # 仅编译 Ubuntu 20.04
./build.sh --latest-stable               # 自动获取并编译最新 Stable version (稳定版本)
./build.sh --latest-mainline 22.04       # 自动获取并编译最新 Mainline version (主线版本，仅 22.04)

# 4. 仅在线解析版本与源码地址，不启动 Docker（演练检查）
./build.sh -v 1.30.8 --dry-run
```

常用参数与环境变量：

- `-v, --version <VER>`：指定 Nginx 版本（如 `1.30.8`、`1.31.10`、`latest-stable`、`latest-mainline`），也兼容旧的 `NGINX_VERSION=1.30.8 ./build.sh` 传参方式。
- `--latest-stable` / `--latest-mainline`：分别选择在线最新的 **Stable version (稳定版本)** 或 **Mainline version (主线版本)**。
- `-l, --list`：在线列出可用版本（标注 **Stable version / 稳定版本** 与 **Mainline version / 主线版本**）后退出。
- `-i, --select`：在线交互式选择版本编号或输入版本号。
- `-c, --channel <stable|mainline>`：限定分支；`-n, --limit <N>`：限制每条分支显示条数（默认 `10`，`0` 为全部）。
- `--dry-run`：仅解析在线 `.dsc` 源码元数据并打印构建计划。
- 环境变量：
  - `APT_MIRROR`：Ubuntu APT 镜像地址（默认 `http://mirrors.aliyun.com/ubuntu`；设为空字符串 `APT_MIRROR=""` 可保持镜像默认的 `archive.ubuntu.com` / `security.ubuntu.com`）。
  - `DOCKER_BUILDER`：指定 Buildx builder 名称（默认自动读取当前 `docker context show`，如本地为 `orbstack`、远程机器为 `default`）。
  - `BUILD_JOBS`：指定并行编译任务数 `parallel=<N>`（默认自动使用容器内 `nproc`）。

## 产物目录结构 (`output/`)

新版脚本按版本号分目录输出，避免覆盖历史产物：

- `output/nginx-<version>/ubuntu20.04-focal/` — 适用于 **Ubuntu 20.04 (Focal Fossa) x86_64**
  - `nginx_<version>-<rev>~focal_amd64.deb`
  - `nginx-dbg_<version>-<rev>~focal_amd64.deb`
  - `deps/*.deb`
  - `SHA256SUMS`
  - `BUILD_INFO.txt`
- `output/nginx-<version>/ubuntu22.04-jammy/` — 适用于 **Ubuntu 22.04 (Jammy Jellyfish) x86_64**
  - `nginx_<version>-<rev>~jammy_amd64.deb`
  - `nginx-dbg_<version>-<rev>~jammy_amd64.deb`
  - `deps/*.deb`
  - `SHA256SUMS`
  - `BUILD_INFO.txt`

> 说明：此前已编译完成的 `1.30.7` 产物仍保留在 `output/ubuntu20.04-focal/` 与 `output/ubuntu22.04-jammy/` 中。
> `libc6`（glibc）属于系统核心运行库，Ubuntu 20.04 / 22.04 原生分别提供 `2.31` / `2.35` 满足依赖要求。直接覆盖安装 `libc6` 容易与目标机的 `libc-bin` / `libc6-dev` / `locales` 版本锁定冲突，因此 `deps/` 中刻意不包含 `libc6`。

## 已验证 1.30.7 实测依赖与导出 `deps/*.deb` 清单

### Ubuntu 20.04 (`focal`)
- **主包 `Depends`**：
  `libc6 (>= 2.28), libcrypt1 (>= 1:4.1.0), libpcre2-8-0 (>= 10.22), libssl1.1 (>= 1.1.1), zlib1g (>= 1:1.1.4), lsb-base (>= 3.0-6)`
- **导出 `deps/` 清单（17 个）**：
  - 核心直连与运行库：`libssl1.1_1.1.1f-1ubuntu2.24_amd64.deb`、`libpcre2-8-0_10.34-7ubuntu0.1_amd64.deb`、`zlib1g_1%3a1.2.11.dfsg-2ubuntu1.5_amd64.deb`、`libcrypt1_1%3a4.4.10-10ubuntu4_amd64.deb`、`lsb-base_11.1.0ubuntu2_all.deb`
  - 传递依赖：`cdebconf_0.251ubuntu1_amd64.deb`、`gcc-10-base_10.5.0-1ubuntu1~20.04_amd64.deb`、`libacl1_2.2.53-6_amd64.deb`、`libbz2-1.0_1.0.8-2_amd64.deb`、`libdebian-installer4_0.110ubuntu3_amd64.deb`、`libgcc-s1_10.5.0-1ubuntu1~20.04_amd64.deb`、`liblzma5_5.2.4-1ubuntu1.1_amd64.deb`、`libnewt0.52_0.52.21-4ubuntu2_amd64.deb`、`libselinux1_3.0-1build2_amd64.deb`、`libslang2_2.3.2-4_amd64.deb`、`libtextwrap1_0.1-14.2_amd64.deb`、`libzstd1_1.4.4+dfsg-3ubuntu0.1_amd64.deb`

### Ubuntu 22.04 (`jammy`)
- **主包 `Depends`**：
  `libc6 (>= 2.34), libcrypt1 (>= 1:4.1.0), libpcre2-8-0 (>= 10.22), libssl3 (>= 3.0.0~~alpha1), zlib1g (>= 1:1.1.4), lsb-base (>= 3.0-6)`
- **导出 `deps/` 清单（17 个）**：
  - 核心直连与运行库：`libssl3_3.0.2-0ubuntu1.30_amd64.deb`、`libpcre2-8-0_10.39-3ubuntu0.2_amd64.deb`、`zlib1g_1%3a1.2.11.dfsg-2ubuntu9.2_amd64.deb`、`libcrypt1_1%3a4.4.27-1_amd64.deb`、`lsb-base_11.1.0ubuntu4_all.deb`
  - 传递依赖：`cdebconf_0.261ubuntu1_amd64.deb`、`gcc-12-base_12.3.0-1ubuntu1~22.04.3_amd64.deb`、`libacl1_2.3.1-1_amd64.deb`、`libbz2-1.0_1.0.8-5ubuntu0.1_amd64.deb`、`libdebian-installer4_0.122ubuntu3_amd64.deb`、`libgcc-s1_12.3.0-1ubuntu1~22.04.3_amd64.deb`、`liblzma5_5.2.5-2ubuntu1.2_amd64.deb`、`libnewt0.52_0.52.21-5ubuntu2_amd64.deb`、`libselinux1_3.3-1build2_amd64.deb`、`libslang2_2.3.2-5ubuntu0.1_amd64.deb`、`libtextwrap1_0.1-15build1_amd64.deb`、`libzstd1_1.4.8+dfsg-3build1_amd64.deb`

## 目标机安装与升级步骤

请根据目标服务器的 Ubuntu 版本选择对应的目录（`ubuntu20.04-focal` 或 `ubuntu22.04-jammy`）上传。

### 1. 校验文件完整性

```bash
cd ubuntu20.04-focal   # 或 cd ubuntu22.04-jammy
sha256sum -c SHA256SUMS
```

### 2. 离线安装 / 解决第三方依赖版本不一致（推荐）

将 `deps/` 下的第三方依赖包与主包一次性交给 `dpkg -i`（`dpkg` 会自动处理安装顺序）：

```bash
# Ubuntu 20.04
sudo dpkg -i deps/*.deb nginx_<version>-1~focal_amd64.deb

# Ubuntu 22.04
sudo dpkg -i deps/*.deb nginx_<version>-1~jammy_amd64.deb
```

### 3. 在线服务器替代方案

```bash
# Ubuntu 20.04
sudo apt update && sudo apt install ./nginx_<version>-1~focal_amd64.deb

# Ubuntu 22.04
sudo apt update && sudo apt install ./nginx_<version>-1~jammy_amd64.deb
```

### 4. 升级注意事项

- 若目标机已存在自定义配置，`dpkg` 询问是否覆盖配置文件时直接回车保留现有配置（默认 `N`）。
- 若目标机先前安装了 Ubuntu 自带的 `nginx-common` / `nginx-core`（会被新包替换），升级前建议先备份配置目录：
  ```bash
  sudo cp -a /etc/nginx /etc/nginx.bak.$(date +%F)
  ```

### 5. 安装后验证

```bash
nginx -V
sudo nginx -t
sudo systemctl status nginx
```
