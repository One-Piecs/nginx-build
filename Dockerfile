# syntax=docker/dockerfile:1

ARG UBUNTU_VERSION=20.04

FROM ubuntu:${UBUNTU_VERSION} AS builder

ARG UBUNTU_VERSION=20.04
ARG DISTRO_CODENAME=focal
ARG NGINX_VERSION=1.30.8
ARG NGINX_CHANNEL=stable
ARG NGINX_POOL_URL=https://nginx.org/packages/ubuntu/pool/nginx/n/nginx
ARG NGINX_SRC_REV=1
ARG NGINX_SRC_CODENAME=jammy
ARG BUILD_JOBS=""
ARG APT_MIRROR=""
ENV DEBIAN_FRONTEND=noninteractive

RUN rm -f /etc/apt/apt.conf.d/docker-clean \
    && printf 'Acquire::http::Pipeline-Depth "0";\nAcquire::http::No-Cache "true";\nAcquire::BrokenProxy "true";\nAcquire::Retries "5";\n' > /etc/apt/apt.conf.d/99retries \
    && if [ -n "${APT_MIRROR}" ]; then \
        sed -i -E "s#http://(archive|security)\\.ubuntu\\.com/ubuntu#${APT_MIRROR}#g" /etc/apt/sources.list; \
    fi

RUN --mount=type=cache,id=apt-cache-${DISTRO_CODENAME},target=/var/cache/apt,sharing=locked \
    set -eux; \
    for i in 1 2 3; do \
        if apt-get update && apt-get install -y --no-install-recommends \
            build-essential \
            fakeroot \
            debhelper \
            quilt \
            lsb-release \
            libssl-dev \
            libpcre2-dev \
            zlib1g-dev \
            curl \
            ca-certificates \
            xz-utils \
            file; then \
            break; \
        fi; \
        [ "${i}" -eq 3 ] && exit 1; \
        sleep 3; \
    done

WORKDIR /build

RUN set -eux; \
    DSC_FILE="nginx_${NGINX_VERSION}-${NGINX_SRC_REV}~${NGINX_SRC_CODENAME}.dsc"; \
    curl -fsSL --retry 3 "${NGINX_POOL_URL}/${DSC_FILE}" -o "${DSC_FILE}"; \
    awk '/^Checksums-Sha256:/{in_block=1; next} in_block && /^ /{print $1 "  " $3; next} in_block{exit}' "${DSC_FILE}" > /tmp/dsc.sha256; \
    test "$(wc -l < /tmp/dsc.sha256)" -eq 2; \
    ORIG_TAR="$(awk '$2 ~ /\.orig\.tar\./ {print $2; exit}' /tmp/dsc.sha256)"; \
    DEB_TAR="$(awk '$2 ~ /\.debian\.tar\./ {print $2; exit}' /tmp/dsc.sha256)"; \
    test -n "${ORIG_TAR}"; \
    test -n "${DEB_TAR}"; \
    curl -fsSL --retry 3 "${NGINX_POOL_URL}/${ORIG_TAR}" -o "${ORIG_TAR}"; \
    curl -fsSL --retry 3 "${NGINX_POOL_URL}/${DEB_TAR}" -o "${DEB_TAR}"; \
    sha256sum -c /tmp/dsc.sha256; \
    rm -f /tmp/dsc.sha256; \
    tar -xf "${ORIG_TAR}"; \
    tar -xf "${DEB_TAR}" -C "nginx-${NGINX_VERSION}"; \
    sed -i "1s/(${NGINX_VERSION}-${NGINX_SRC_REV}~${NGINX_SRC_CODENAME}) ${NGINX_SRC_CODENAME};/(${NGINX_VERSION}-${NGINX_SRC_REV}~${DISTRO_CODENAME}) ${DISTRO_CODENAME};/" "nginx-${NGINX_VERSION}/debian/changelog"; \
    head -n 1 "nginx-${NGINX_VERSION}/debian/changelog" | grep -qxE "nginx \(${NGINX_VERSION}-${NGINX_SRC_REV}~${DISTRO_CODENAME}\) ${DISTRO_CODENAME};.*"

RUN set -eux; \
    cd "/build/nginx-${NGINX_VERSION}"; \
    JOBS="${BUILD_JOBS:-$(nproc)}"; \
    DEB_BUILD_OPTIONS="parallel=${JOBS}" dpkg-buildpackage -b -uc -us; \
    mkdir -p /out; \
    cp -v "/build/nginx_${NGINX_VERSION}-${NGINX_SRC_REV}~${DISTRO_CODENAME}_amd64.deb" /out/; \
    cp -v "/build/nginx-dbg_${NGINX_VERSION}-${NGINX_SRC_REV}~${DISTRO_CODENAME}_amd64.deb" /out/

RUN set -eux; \
    NGINX_DEB="/out/nginx_${NGINX_VERSION}-${NGINX_SRC_REV}~${DISTRO_CODENAME}_amd64.deb"; \
    DEPENDS_RAW="$(dpkg-deb -f "${NGINX_DEB}" Depends)"; \
    DIRECT_PKGS="$(printf '%s\n' "${DEPENDS_RAW}" \
        | tr ',' '\n' \
        | sed -E 's/\|.*//; s/\([^)]*\)//g; s/:[^[:space:]]+//g; s/^[[:space:]]+//; s/[[:space:]]+$//' \
        | grep -v '^$' \
        | sort -u)"; \
    ALL_CANDIDATES="$(apt-cache depends --recurse --no-recommends --no-suggests --no-conflicts --no-breaks --no-replaces --no-enhances ${DIRECT_PKGS} \
        | awk '/^[a-z0-9][a-z0-9.+-]*$/ { print $1 }' \
        | sort -u)"; \
    DOWNLOAD_PKGS=""; \
    for pkg in ${ALL_CANDIDATES}; do \
        case "${pkg}" in \
            libc6|debconf|debconf-2.0) continue ;; \
        esac; \
        SHOW_OUT="$(apt-cache show "${pkg}" 2>/dev/null || true)"; \
        if [ -z "${SHOW_OUT}" ]; then \
            continue; \
        fi; \
        if printf '%s\n' "${SHOW_OUT}" | grep -q '^Essential: yes$'; then \
            continue; \
        fi; \
        DOWNLOAD_PKGS="${DOWNLOAD_PKGS} ${pkg}"; \
    done; \
    mkdir -p /out/deps; \
    chmod 1777 /out/deps; \
    for i in 1 2 3; do \
        rm -f /out/deps/*.deb; \
        if (cd /out/deps && apt-get download ${DOWNLOAD_PKGS}); then \
            break; \
        fi; \
        [ "${i}" -eq 3 ] && exit 1; \
        sleep 3; \
    done; \
    chmod 755 /out/deps; \
    ls -1 /out/deps/*.deb >/dev/null

RUN set -eux; \
    NGINX_DEB="/out/nginx_${NGINX_VERSION}-${NGINX_SRC_REV}~${DISTRO_CODENAME}_amd64.deb"; \
    NGINX_BIN="/build/nginx-${NGINX_VERSION}/debian/build-nginx/objs/nginx"; \
    { \
        echo "=== BUILD TARGET ==="; \
        echo "Nginx Version: ${NGINX_VERSION}"; \
        echo "Nginx Track: ${NGINX_CHANNEL}"; \
        echo "Source DSC: ${NGINX_POOL_URL}/nginx_${NGINX_VERSION}-${NGINX_SRC_REV}~${NGINX_SRC_CODENAME}.dsc"; \
        cat /etc/os-release; \
        echo "Architecture: $(dpkg --print-architecture)"; \
        echo ""; \
        echo "=== DEB INFO ==="; \
        dpkg-deb -I "${NGINX_DEB}"; \
        echo ""; \
        echo "=== DEB CONTENTS ==="; \
        dpkg-deb -c "${NGINX_DEB}"; \
        echo ""; \
        echo "=== BINARY FILE ==="; \
        file "${NGINX_BIN}"; \
        echo ""; \
        echo "=== BINARY LDD ==="; \
        ldd "${NGINX_BIN}"; \
        echo ""; \
        echo "=== NGINX -V ==="; \
        "${NGINX_BIN}" -V 2>&1; \
        echo ""; \
        echo "=== EXPORTED DEPS ==="; \
        for f in /out/deps/*.deb; do \
            dpkg-deb -f "${f}" Package Version Architecture | tr '\n' '\t'; \
            printf '%s\n' "$(basename "${f}")"; \
        done; \
    } > /out/BUILD_INFO.txt; \
    cd /out && sha256sum nginx*.deb deps/*.deb > SHA256SUMS

FROM scratch AS export
COPY --from=builder /out/ /
