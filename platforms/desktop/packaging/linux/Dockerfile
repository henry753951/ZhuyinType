# The Linux build environment of the packages: Debian 13 (glibc 2.41, Fcitx 5.1.12), so the .deb and .rpm install on
# Debian 13, Ubuntu 24.04 and later (nothing here needs more than glibc 2.39), Fedora 42 and later, openSUSE Tumbleweed.
# scripts/build.sh builds this image (tagged by the hash of this file and rust-toolchain.toml) and compiles in it.
# The `tester` stage adds what the addon's integration tests run: Fcitx 5 and IBus with their Qt and GTK frontends, Qt 6
# Widgets and GTK 3 for the probe applications, Xvfb and xdotool, a D-Bus session and Mesa's software Vulkan.
# The official Rust image already holds the toolchain rust-toolchain.toml pins; RUSTUP_TOOLCHAIN makes cargo use it
# as it is, so nothing is downloaded at build time.
# build.sh passes the version from rust-toolchain.toml; the default only keeps the FROM line valid.
ARG RUST_VERSION=1
FROM rust:${RUST_VERSION}-slim-trixie AS builder
ARG RUST_VERSION
ENV RUSTUP_TOOLCHAIN=${RUST_VERSION}

# A nearer Debian mirror (ZT_DEBIAN_MIRROR for build.sh), e.g. http://free.nchc.org.tw/debian.  With
# https://deb.debian.org/debian the security updates come over HTTPS too.
# The secret `ca` is the certificate bundle of a proxy that opens HTTPS (a Claude Code cloud session); build.sh gives it.
ARG DEBIAN_MIRROR
RUN --mount=type=secret,id=ca,mode=0444 \
    if [ "$DEBIAN_MIRROR" = https://deb.debian.org/debian ]; then \
      sed -i "s|^URIs: http://deb.debian.org/|URIs: https://deb.debian.org/|" /etc/apt/sources.list.d/debian.sources; \
    elif [ -n "$DEBIAN_MIRROR" ]; then \
      sed -i "s|^URIs: http://deb.debian.org/debian$|URIs: $DEBIAN_MIRROR|" /etc/apt/sources.list.d/debian.sources; \
    fi \
 && if [ -s /run/secrets/ca ]; then echo 'Acquire::https::CAInfo "/run/secrets/ca";' > /etc/apt/apt.conf.d/ca; fi \
 && apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      ca-certificates curl git build-essential pkg-config cmake ninja-build python3 binutils dpkg-dev file \
      libxkbcommon-dev libxkbcommon-x11-dev libxcb1-dev libwayland-dev libvulkan-dev libegl-dev \
      libfontconfig-dev libfreetype-dev \
      libfcitx5core-dev libfcitx5config-dev libfcitx5utils-dev fcitx5-modules-dev nlohmann-json3-dev libibus-1.0-dev \
 && rm -rf /var/lib/apt/lists/* /etc/apt/apt.conf.d/ca

FROM builder AS tester
RUN --mount=type=secret,id=ca,mode=0444 \
    if [ -s /run/secrets/ca ]; then echo 'Acquire::https::CAInfo "/run/secrets/ca";' > /etc/apt/apt.conf.d/ca; fi \
 && apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      fcitx5 fcitx5-modules fcitx5-frontend-qt6 fcitx5-frontend-gtk3 ibus ibus-gtk3 qt6-base-dev libgtk-3-dev \
      xvfb xauth xdotool x11-utils dbus-x11 dbus-daemon mesa-vulkan-drivers libvulkan1 libegl1 \
      fonts-noto-core fonts-noto-cjk procps \
 && rm -rf /var/lib/apt/lists/* /etc/apt/apt.conf.d/ca
