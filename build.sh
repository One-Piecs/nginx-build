#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STABLE_POOL_URL="https://nginx.org/packages/ubuntu/pool/nginx/n/nginx"
MAINLINE_POOL_URL="https://nginx.org/packages/mainline/ubuntu/pool/nginx/n/nginx"

DOCKER_BUILDER="${DOCKER_BUILDER:-$(docker context show 2>/dev/null || echo default)}"
BUILD_JOBS="${BUILD_JOBS:-}"
APT_MIRROR="${APT_MIRROR-http://mirrors.aliyun.com/ubuntu}"

ACTION=""
REQ_VERSION=""
REQ_CHANNEL=""
LIMIT=10
DRY_RUN=0
TARGETS=()

CACHE_DIR="$(mktemp -d)"
trap 'rm -rf "${CACHE_DIR}"' EXIT

usage() {
    cat <<'EOF'
用法: ./build.sh [选项] [Ubuntu版本...]

支持通过参数直接指定版本，或在线从 nginx.org 获取版本列表并区分展示
Stable version (稳定版本) 与 Mainline version (主线版本) 供选择编译。

选项:
  -v, --version <VER>         指定 Nginx 版本 (如 1.30.8, 1.31.10,
                              latest-stable, stable, latest-mainline, mainline)
      --latest-stable         自动选择最新 Stable version (稳定版本)
      --latest-mainline       自动选择最新 Mainline version (主线版本)
  -l, --list                  在线列出 Stable / Mainline 可用版本后退出
  -i, --select                在线获取版本列表并交互式选择要编译的版本
  -c, --channel <TRACK>       限定或指定版本分支: stable 或 mainline
  -n, --limit <N>             列表每条分支最多显示最近 N 个版本 (默认: 10, 0 表示全部)
      --dry-run               仅在线解析版本与源码元数据并打印构建计划，不启动 Docker
  -h, --help                  显示帮助信息

位置参数:
  [Ubuntu版本...]             目标 Ubuntu 发行版 (支持 20.04, 22.04; 默认: 20.04 22.04)

环境变量:
  NGINX_VERSION               兼容环境变量传参 (未传 -v/--latest-* 时生效)
  APT_MIRROR                  APT 镜像源 (默认: http://mirrors.aliyun.com/ubuntu; 设 "" 用官方源)
  DOCKER_BUILDER              Buildx builder 名称 (默认: 自动检测 docker context show)
  BUILD_JOBS                  并行编译线程数 (默认: 容器内 nproc)

示例:
  ./build.sh --list                            # 在线查看 Stable / Mainline 最新版本列表
  ./build.sh -v 1.30.8                         # 编译 1.30.8 (20.04 + 22.04)
  ./build.sh --latest-stable 20.04             # 编译最新 Stable version (仅 20.04)
  ./build.sh --latest-mainline 22.04           # 编译最新 Mainline version (仅 22.04)
  ./build.sh --select                          # 在线交互式选择 Stable / Mainline 版本
EOF
}

codename_for_version() {
    case "$1" in
        20.04) echo "focal" ;;
        22.04) echo "jammy" ;;
        *)
            echo "ERROR: 不支持的 Ubuntu 版本 '$1'（仅支持 20.04 或 22.04）" >&2
            exit 1
            ;;
    esac
}

pool_url_for_channel() {
    case "$1" in
        stable) echo "${STABLE_POOL_URL}" ;;
        mainline) echo "${MAINLINE_POOL_URL}" ;;
        *)
            echo "ERROR: 不支持的版本分支 '$1'（仅支持 stable 或 mainline）" >&2
            exit 1
            ;;
    esac
}

channel_label() {
    case "$1" in
        stable) echo "Stable version (稳定版本)" ;;
        mainline) echo "Mainline version (主线版本)" ;;
        *) echo "$1" ;;
    esac
}

ensure_pool_html() {
    local channel="$1"
    local cache_file="${CACHE_DIR}/${channel}.html"
    local url
    if [ ! -s "${cache_file}" ]; then
        url="$(pool_url_for_channel "${channel}")/"
        if ! curl -fsSL --retry 3 --max-time 20 "${url}" -o "${cache_file}"; then
            echo "ERROR: 无法获取在线版本列表: ${url}" >&2
            exit 1
        fi
    fi
    printf '%s\n' "${cache_file}"
}

list_channel_versions() {
    local channel="$1"
    local html_file
    html_file="$(ensure_pool_html "${channel}")"
    (grep -oE 'nginx_[0-9]+\.[0-9]+\.[0-9]+-[0-9]+~[a-z]+\.dsc' "${html_file}" || true) \
        | sed -E 's/^nginx_([0-9]+\.[0-9]+\.[0-9]+)-.*/\1/' \
        | sort -u \
        | sort -t. -k1,1nr -k2,2nr -k3,3nr
}

MENU_VERSIONS=()
MENU_CHANNELS=()

add_menu_section() {
    local channel="$1"
    local limit="$2"
    local header="$3"
    local tag="$4"
    local latest_note="$5"
    local all_file="${CACHE_DIR}/${channel}_versions.txt"
    local total
    local shown=0
    local ver
    local num
    local suffix

    list_channel_versions "${channel}" > "${all_file}"
    total="$(wc -l < "${all_file}" | tr -d ' ')"
    if [ "${total}" -eq 0 ]; then
        echo "ERROR: 未在 ${channel} 源中解析到任何可用版本" >&2
        exit 1
    fi

    echo ""
    echo "${header}"
    while IFS= read -r ver; do
        [ -z "${ver}" ] && continue
        if [ "${limit}" -gt 0 ] && [ "${shown}" -ge "${limit}" ]; then
            break
        fi
        MENU_VERSIONS+=("${ver}")
        MENU_CHANNELS+=("${channel}")
        num="${#MENU_VERSIONS[@]}"
        suffix=""
        if [ "${shown}" -eq 0 ]; then
            suffix="  <- ${latest_note}"
        fi
        printf "  %2d) %-8s [%s]%s\n" "${num}" "${ver}" "${tag}" "${suffix}"
        shown=$((shown + 1))
    done < "${all_file}"

    if [ "${limit}" -gt 0 ] && [ "${total}" -gt "${shown}" ]; then
        echo "      ... 共 ${total} 个版本（当前仅显示最新 ${shown} 个，可加 --limit 0 查看全部）"
    fi
}

build_and_print_menu() {
    local limit="$1"
    MENU_VERSIONS=()
    MENU_CHANNELS=()

    echo "正在从 nginx.org 获取在线可用版本列表..."
    if [ -z "${REQ_CHANNEL}" ] || [ "${REQ_CHANNEL}" = "stable" ]; then
        add_menu_section \
            "stable" \
            "${limit}" \
            "[1] Stable version (稳定版本) — 生产推荐" \
            "Stable version / 稳定版本" \
            "最新 Stable version"
    fi
    if [ -z "${REQ_CHANNEL}" ] || [ "${REQ_CHANNEL}" = "mainline" ]; then
        add_menu_section \
            "mainline" \
            "${limit}" \
            "[2] Mainline version (主线版本) — 最新特性" \
            "Mainline version / 主线版本" \
            "最新 Mainline version"
    fi
}

interactive_select_version() {
    local choice=""
    local idx
    local max_num
    local default_ver
    local default_label

    build_and_print_menu "${LIMIT}"
    if [ "${#MENU_VERSIONS[@]}" -eq 0 ]; then
        echo "ERROR: 没有可供选择的版本" >&2
        exit 1
    fi

    max_num="${#MENU_VERSIONS[@]}"
    default_ver="${MENU_VERSIONS[0]}"
    default_label="$(channel_label "${MENU_CHANNELS[0]}")"

    while true; do
        printf "\n请选择构建版本 [序号 1-%d, 版本号如 1.30.8, 或 latest-stable / latest-mainline; 回车默认 1 (%s %s)]: " \
            "${max_num}" "${default_ver}" "${default_label}"
        if ! IFS= read -r choice; then
            choice=""
        fi
        choice="$(printf '%s' "${choice}" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"

        if [ -z "${choice}" ]; then
            REQ_VERSION="${MENU_VERSIONS[0]}"
            REQ_CHANNEL="${MENU_CHANNELS[0]}"
            return 0
        fi

        case "${choice}" in
            *[!0-9]*)
                REQ_VERSION="${choice}"
                return 0
                ;;
            *)
                if [ "${choice}" -ge 1 ] && [ "${choice}" -le "${max_num}" ]; then
                    idx=$((choice - 1))
                    REQ_VERSION="${MENU_VERSIONS[$idx]}"
                    REQ_CHANNEL="${MENU_CHANNELS[$idx]}"
                    return 0
                fi
                echo "ERROR: 序号超出范围 (1-${max_num}): ${choice}" >&2
                if [ ! -t 0 ]; then
                    exit 1
                fi
                ;;
        esac
    done
}

find_dsc_in_channel() {
    local ver="$1"
    local channel="$2"
    local html_file
    local ver_re
    html_file="$(ensure_pool_html "${channel}")"
    ver_re="$(printf '%s' "${ver}" | sed 's/\./\\./g')"
    (grep -oE "nginx_${ver_re}-[0-9]+~[a-z]+\\.dsc" "${html_file}" || true) | sort -u
}

resolve_version_metadata() {
    local ver="${REQ_VERSION}"
    local channel="${REQ_CHANNEL}"
    local dsc_matches=""
    local candidate_codename
    local chosen_codename=""
    local rev=""

    case "${ver}" in
        latest-stable|stable)
            channel="stable"
            ver="$(list_channel_versions "stable" | head -n 1)"
            ;;
        latest-mainline|mainline)
            channel="mainline"
            ver="$(list_channel_versions "mainline" | head -n 1)"
            ;;
    esac

    if [ -z "${ver}" ]; then
        echo "ERROR: 未能解析出 Nginx 版本号" >&2
        exit 1
    fi

    if ! printf '%s\n' "${ver}" | grep -qxE '[0-9]+\.[0-9]+\.[0-9]+'; then
        echo "ERROR: 无效的 Nginx 版本号 '${ver}'（示例: 1.30.8, 1.31.10, latest-stable, latest-mainline）" >&2
        exit 1
    fi

    if [ -n "${channel}" ]; then
        dsc_matches="$(find_dsc_in_channel "${ver}" "${channel}")"
        if [ -z "${dsc_matches}" ]; then
            echo "ERROR: 在 $(channel_label "${channel}") 源中未找到 Nginx ${ver}；可运行 ./build.sh --list 查看可用版本" >&2
            exit 1
        fi
    else
        dsc_matches="$(find_dsc_in_channel "${ver}" "stable")"
        if [ -n "${dsc_matches}" ]; then
            channel="stable"
        else
            dsc_matches="$(find_dsc_in_channel "${ver}" "mainline")"
            if [ -n "${dsc_matches}" ]; then
                channel="mainline"
            fi
        fi
        if [ -z "${dsc_matches}" ]; then
            echo "ERROR: 在 Stable 与 Mainline 官方源中均未找到 Nginx ${ver}；可运行 ./build.sh --list 查看可用版本" >&2
            exit 1
        fi
    fi

    for candidate_codename in jammy focal noble; do
        if printf '%s\n' "${dsc_matches}" | grep -qE "~${candidate_codename}\\.dsc$"; then
            chosen_codename="${candidate_codename}"
            break
        fi
    done

    if [ -z "${chosen_codename}" ]; then
        chosen_codename="$(printf '%s\n' "${dsc_matches}" | head -n 1 | sed -E 's/^.*~([a-z]+)\.dsc$/\1/')"
    fi

    rev="$(printf '%s\n' "${dsc_matches}" \
        | grep -E "~${chosen_codename}\\.dsc$" \
        | sed -E 's/^nginx_[^-]+-([0-9]+)~.*$/\1/' \
        | sort -nr \
        | head -n 1)"

    if [ -z "${chosen_codename}" ] || [ -z "${rev}" ]; then
        echo "ERROR: 解析 Nginx ${ver} 的 .dsc 源码包信息失败" >&2
        exit 1
    fi

    NGINX_VERSION="${ver}"
    NGINX_CHANNEL="${channel}"
    NGINX_POOL_URL="$(pool_url_for_channel "${channel}")"
    NGINX_SRC_REV="${rev}"
    NGINX_SRC_CODENAME="${chosen_codename}"
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        -v|--version)
            if [ "$#" -lt 2 ]; then
                echo "ERROR: $1 需要提供版本号参数" >&2
                exit 1
            fi
            REQ_VERSION="$2"
            shift 2
            ;;
        --version=*)
            REQ_VERSION="${1#*=}"
            shift
            ;;
        --latest-stable)
            REQ_VERSION="latest-stable"
            REQ_CHANNEL="stable"
            shift
            ;;
        --latest-mainline)
            REQ_VERSION="latest-mainline"
            REQ_CHANNEL="mainline"
            shift
            ;;
        -l|--list)
            ACTION="list"
            shift
            ;;
        -i|--select)
            ACTION="select"
            shift
            ;;
        -c|--channel)
            if [ "$#" -lt 2 ]; then
                echo "ERROR: $1 需要提供 stable 或 mainline" >&2
                exit 1
            fi
            REQ_CHANNEL="$2"
            shift 2
            ;;
        --channel=*)
            REQ_CHANNEL="${1#*=}"
            shift
            ;;
        -n|--limit)
            if [ "$#" -lt 2 ]; then
                echo "ERROR: $1 需要提供整数参数" >&2
                exit 1
            fi
            LIMIT="$2"
            shift 2
            ;;
        --limit=*)
            LIMIT="${1#*=}"
            shift
            ;;
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        --)
            shift
            while [ "$#" -gt 0 ]; do
                TARGETS+=("$1")
                shift
            done
            ;;
        -*)
            echo "ERROR: 未知选项 '$1'，请使用 --help 查看用法" >&2
            exit 1
            ;;
        *)
            TARGETS+=("$1")
            shift
            ;;
    esac
done

if [ -n "${REQ_CHANNEL}" ]; then
    case "${REQ_CHANNEL}" in
        stable|mainline) ;;
        *)
            echo "ERROR: --channel 仅支持 stable 或 mainline，收到: '${REQ_CHANNEL}'" >&2
            exit 1
            ;;
    esac
fi

case "${LIMIT}" in
    ''|*[!0-9]*)
        echo "ERROR: --limit 必须是非负整数，收到: '${LIMIT}'" >&2
        exit 1
        ;;
esac

if [ "${#TARGETS[@]}" -eq 0 ]; then
    TARGETS=("20.04" "22.04")
fi

for ver in "${TARGETS[@]}"; do
    codename_for_version "${ver}" >/dev/null
done

if [ "${ACTION}" = "list" ]; then
    build_and_print_menu "${LIMIT}"
    exit 0
fi

if [ "${ACTION}" = "select" ]; then
    interactive_select_version
elif [ -z "${REQ_VERSION}" ]; then
    if [ -n "${NGINX_VERSION:-}" ]; then
        REQ_VERSION="${NGINX_VERSION}"
    elif [ -t 0 ]; then
        interactive_select_version
    else
        echo "INFO: 检测到非交互式环境且未指定 -v，默认选择最新 Stable version (稳定版本)..."
        REQ_VERSION="latest-stable"
        REQ_CHANNEL="${REQ_CHANNEL:-stable}"
    fi
fi

resolve_version_metadata

OUTPUT_ROOT="${SCRIPT_DIR}/output/nginx-${NGINX_VERSION}"
echo "============================================================"
echo "Nginx Version : ${NGINX_VERSION}"
echo "Track         : $(channel_label "${NGINX_CHANNEL}")"
echo "Source DSC    : ${NGINX_POOL_URL}/nginx_${NGINX_VERSION}-${NGINX_SRC_REV}~${NGINX_SRC_CODENAME}.dsc"
echo "Targets       : ${TARGETS[*]} (linux/amd64)"
echo "Docker Builder: ${DOCKER_BUILDER}"
echo "Output Root   : ${OUTPUT_ROOT}"
echo "============================================================"

if [ "${DRY_RUN}" -eq 1 ]; then
    echo "Dry-run 模式：跳过 Docker 编译与离线安装验证。"
    exit 0
fi

for ver in "${TARGETS[@]}"; do
    codename="$(codename_for_version "${ver}")"
    out_dir="${OUTPUT_ROOT}/ubuntu${ver}-${codename}"

    echo "============================================================"
    echo "[1/3] Cleaning output directory: ${out_dir}"
    rm -rf "${out_dir}"
    mkdir -p "${out_dir}"

    echo "[2/3] Building nginx ${NGINX_VERSION} ($(channel_label "${NGINX_CHANNEL}")) for Ubuntu ${ver} (${codename}) linux/amd64 using builder '${DOCKER_BUILDER}'..."
    docker buildx build \
        --builder "${DOCKER_BUILDER}" \
        --progress=plain \
        --platform linux/amd64 \
        --build-arg "UBUNTU_VERSION=${ver}" \
        --build-arg "DISTRO_CODENAME=${codename}" \
        --build-arg "NGINX_VERSION=${NGINX_VERSION}" \
        --build-arg "NGINX_CHANNEL=${NGINX_CHANNEL}" \
        --build-arg "NGINX_POOL_URL=${NGINX_POOL_URL}" \
        --build-arg "NGINX_SRC_REV=${NGINX_SRC_REV}" \
        --build-arg "NGINX_SRC_CODENAME=${NGINX_SRC_CODENAME}" \
        --build-arg "BUILD_JOBS=${BUILD_JOBS}" \
        --build-arg "APT_MIRROR=${APT_MIRROR}" \
        --target export \
        --output "type=local,dest=${out_dir}" \
        "${SCRIPT_DIR}"

    echo "[3/3] Verifying offline installation on clean ubuntu:${ver} (linux/amd64)..."
    docker run --rm \
        --platform linux/amd64 \
        --network none \
        -e DEBIAN_FRONTEND=noninteractive \
        -v "${out_dir}:/pkg:ro" \
        "ubuntu:${ver}" \
        bash -euxc '
            dpkg -i /pkg/deps/*.deb "/pkg/nginx_${1}-${2}~${3}_amd64.deb"
            dpkg -s nginx | grep -E "^(Package|Status|Architecture|Version|Depends):"
            LDD_OUT="$(ldd /usr/sbin/nginx)"
            echo "${LDD_OUT}"
            if printf "%s\n" "${LDD_OUT}" | grep -q "not found"; then
                echo "ERROR: unresolved shared library detected" >&2
                exit 1
            fi
            /usr/sbin/nginx -V 2>&1 | grep -F "nginx/${1}"
            /usr/sbin/nginx -t
        ' _ "${NGINX_VERSION}" "${NGINX_SRC_REV}" "${codename}"

    echo "Completed Ubuntu ${ver} (${codename}) -> ${out_dir}"
done

echo "All requested builds and offline verifications succeeded."
