#!/usr/bin/env bash
set -euo pipefail

packages=(ca-certificates curl git jq make python3 util-linux zstd)
case "${1:?Supply a build target}" in
    qt)
        packages+=(build-essential clang-21/trixie-backports cmake ninja-build pkg-config libdbus-1-dev libegl-dev
            libfontconfig1-dev libfreetype-dev libgl-dev libpng-dev libtiff-dev
            libvulkan-dev libwebp-dev libx11-dev libx11-xcb-dev libxcb-cursor-dev
            libxcb-icccm4-dev libxcb-image0-dev libxcb-keysyms1-dev libxcb-randr0-dev
            libxcb-render-util0-dev libxcb-shape0-dev libxcb-shm0-dev libxcb-sync-dev
            libxcb-util-dev libxcb-xfixes0-dev libxcb-xkb-dev libxkbcommon-x11-dev
            libxrender-dev zlib1g-dev)
        ;;
    netsim)
        packages+=(bubblewrap)
        ;;
    graphics | graphics-angle | graphics-swiftshader-gles | graphics-swiftshader-vulkan | graphics-vulkan | graphics-mesa)
        packages+=(bison build-essential clang-21/trixie-backports cmake flex glslang-tools
            libdrm-dev libelf-dev libexpat1-dev libgl-dev libglib2.0-dev libpci-dev libunwind-dev
            libvulkan-dev libwayland-dev libx11-xcb-dev libxcb-dri3-dev libxcb-glx0-dev
            libxcb-present-dev libxcb-randr0-dev libxcb-shm0-dev libxfixes-dev
            libxrandr-dev libxshmfence-dev libxxf86vm-dev
            llvm-21-dev/trixie-backports meson ninja-build patch pkg-config
            spirv-tools xvfb zlib1g-dev)
        if [[ $1 == graphics || $1 == graphics-angle ]]; then
            packages+=(libxi-dev)
        fi
        if [[ $1 == graphics || $1 == graphics-mesa ]]; then
            packages+=(python3-mako python3-markupsafe python3-packaging python3-yaml)
        fi
        ;;
    firmware)
        packages+=(binutils build-essential gcc-multilib liblzma-dev nasm perl)
        ;;
    package)
        packages+=(bison build-essential clang-21/trixie-backports cmake e2fsprogs flex
            libegl-dev libgl-dev libglib2.0-dev libglu1-mesa-dev libpng16-16t64 libpulse-dev
            libunwind-dev libvpx-dev libx11-dev libx11-xcb-dev libxcb1-dev
            libxi-dev libxinerama-dev libxml2-dev libxrandr-dev ninja-build
            patch pkg-config uuid-dev zlib1g-dev)
        ;;
    verify)
        packages+=(binutils bubblewrap busybox-static cpio e2fsprogs file libdrm2 libegl1
            libglib2.0-0t64 libgl1 libllvm21/trixie-backports libpci3 libpng16-16t64 libpulse0 libunwind8 libvpx9 libwayland-client0
            libx11-6 libxi6 libxml2 libxrandr2 libxshmfence1)
        ;;
    *)
        printf 'Unknown build target %s\n' "$1" >&2
        exit 2
        ;;
esac
printf '%s\n' 'deb https://deb.debian.org/debian trixie-backports main' \
    > /etc/apt/sources.list.d/trixie-backports.list
apt-get update
apt-get install --yes --no-install-recommends "${packages[@]}"
