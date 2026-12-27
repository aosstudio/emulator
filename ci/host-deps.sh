#!/usr/bin/env bash
if [ -z "${BASH_VERSION:-}" ]; then
    if ! command -v bash >/dev/null; then
        apk add --no-cache bash
    fi
    exec bash "$0" "$@"
fi
set -euo pipefail

if [[ $(uname -s) == Darwin ]]; then
    target=${1:?Supply a build target}
    if [[ $target != verify ]]; then
        brew install bash cmake gnu-tar make nasm ninja pkgconf zstd
    else
        brew install make
    fi
    if [[ $target == graphics-vulkan && ${EMU_HOST:-aarch64-macos} == aarch64-macos ]]; then
        brew install meson
    fi
    if [[ $target == qt || $target == graphics-angle ]]; then
        if ! xcrun --sdk macosx metal --version; then
            xcodebuild -downloadComponent MetalToolchain
        fi
    fi
    exit
fi

# shellcheck source=/dev/null
. /etc/os-release
if [[ $ID == alpine ]]; then
    packages=(bash ca-certificates coreutils curl git jq make python3 tar util-linux-misc zstd)
    qt_x11=(fontconfig freetype libx11 libxau libxcb libxdmcp libxkbcommon
        xcb-util xcb-util-cursor xcb-util-image xcb-util-keysyms xcb-util-renderutil xcb-util-wm)
    case "${1:?Supply a build target}" in
        qt)
            packages+=(build-base clang21 cmake samurai pkgconf dbus-dev fontconfig-dev
                freetype-dev libpng-dev tiff-dev vulkan-loader-dev libwebp-dev libx11-dev
                libxcb-dev libxkbcommon-dev libxrender-dev mesa-dev wayland-dev zlib-dev linux-headers
                xcb-util-dev xcb-util-cursor-dev xcb-util-image-dev xcb-util-keysyms-dev
                xcb-util-renderutil-dev xcb-util-wm-dev)
            ;;
        netsim)
            packages+=(bubblewrap build-base clang21 gettext-dev linux-headers patch)
            ;;
        graphics | graphics-angle | graphics-swiftshader-gles | graphics-swiftshader-vulkan | graphics-vulkan | graphics-mesa)
            packages+=(bison build-base clang21 cmake flex glslang libdrm-dev elfutils-dev
                expat-dev glib-dev libunwind-dev pciutils-dev vulkan-loader-dev
                wayland-dev libx11-dev libxcb-dev libxfixes-dev libxrandr-dev libxshmfence-dev
                libxxf86vm-dev llvm21-dev mesa-dev meson patch pkgconf samurai
                spirv-tools xvfb-run zlib-dev linux-headers)
            if [[ $1 == graphics || $1 == graphics-angle ]]; then
                packages+=(libxi-dev)
            fi
            if [[ $1 == graphics || $1 == graphics-mesa ]]; then
                packages+=(libxml2-dev llvm21-static py3-mako py3-markupsafe py3-packaging py3-yaml)
            fi
            ;;
        package)
            packages+=(bison build-base bzip2 clang21 cmake e2fsprogs e2fsprogs-extra flex glib-dev
                glu-dev libpng linux-headers pulseaudio-dev libucontext-dev libunwind-dev libvpx-dev
                libx11-dev libxcb-dev libxi-dev libxinerama-dev libxml2-dev libxrandr-dev
                mesa-dev patch patchelf pkgconf samurai util-linux-dev xz zlib-dev "${qt_x11[@]}")
            ;;
        verify)
            packages+=(binutils bubblewrap busybox-static cpio e2fsprogs file
                glib libdrm libgcc libpng libstdc++ libunwind libvpx wayland-libs-client
                libintl libucontext libxi libxml2 libxrandr libxshmfence llvm21-libs mesa-egl mesa-gl pciutils-libs
                libpulse "${qt_x11[@]}")
            ;;
        *)
            printf 'Unknown Alpine build target %s\n' "$1" >&2
            exit 2
            ;;
    esac
    apk add --no-cache "${packages[@]}"
    exit
fi

packages=(ca-certificates curl git jq make python3 util-linux zstd)
case "${1:?Supply a build target}" in
    qt)
        packages+=(build-essential clang-21/trixie-backports cmake ninja-build pkg-config libdbus-1-dev libegl-dev
            libfontconfig1-dev libfreetype-dev libgl-dev libpng-dev libtiff-dev
            libvulkan-dev libwayland-dev libwebp-dev libx11-dev libx11-xcb-dev libxcb-cursor-dev
            libxcb-icccm4-dev libxcb-image0-dev libxcb-keysyms1-dev libxcb-randr0-dev
            libxcb-render-util0-dev libxcb-shape0-dev libxcb-shm0-dev libxcb-sync-dev
            libxcb-util-dev libxcb-xfixes0-dev libxcb-xkb-dev libxkbcommon-x11-dev
            libxrender-dev zlib1g-dev)
        ;;
    netsim)
        packages+=(bubblewrap)
        if [[ $(uname -m) == aarch64 ]]; then
            packages+=(build-essential clang-21/trixie-backports patch)
        fi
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
            patch patchelf pkg-config uuid-dev zlib1g-dev)
        ;;
    verify)
        packages+=(binutils bubblewrap busybox-static cpio e2fsprogs file libdrm2 libegl1
            libglib2.0-0t64 libgl1 libllvm21/trixie-backports libpci3 libpng16-16t64 libpulse0 libsystemd0 libudev1 libunwind8 libvpx9 libwayland-client0
            libx11-6 libxi6 libxml2 libxrandr2 libxshmfence1)
        ;;
    *)
        printf 'Unknown build target %s\n' "$1" >&2
        exit 2
        ;;
esac
if [[ ! -s /etc/ssl/certs/ca-certificates.crt ]]; then
    apt-get update
    apt-get install --yes --no-install-recommends ca-certificates
fi
printf '%s\n' 'deb https://deb.debian.org/debian trixie-backports main' \
    > /etc/apt/sources.list.d/trixie-backports.list
apt-get update
apt-get install --yes --no-install-recommends "${packages[@]}"
