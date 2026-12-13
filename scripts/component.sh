#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
umask 022
component=$1
case "$component" in
    qt | netsim | firmware | package | windows-host-libraries) build_script=$component ;;
    graphics-angle | graphics-swiftshader-gles | graphics-swiftshader-vulkan | graphics-vulkan | graphics-mesa)
        build_script=graphics
        ;;
    *) printf 'Unknown component %s\n' "$component" >&2; exit 2 ;;
esac
EMU_HOST=$("${PYTHON:-python3}" scripts/host.py)
if [[ $component == firmware && $EMU_HOST != x86_64-linux-gnu ]]; then
    if [[ -s out/components/firmware.tar.zst ]]; then
        exit 0
    fi
    printf 'Supply out/components/firmware.tar.zst from the Debian x86-64 firmware build.\n' >&2
    exit 1
fi
EMU_ARCH=${EMU_HOST%%-*}
EMU_COMPONENTS="out/components/$EMU_HOST"
EMU_HOST_LIB=/usr/lib
EMU_HOST_INCLUDE=/usr/include
if [[ $EMU_HOST == *-gnu ]]; then
    EMU_HOST_LIB+="/$EMU_HOST"
    EMU_HOST_INCLUDE+="/$EMU_HOST"
fi
EMU_HOST_TAG="linux-$EMU_ARCH"
EMU_TAR=tar
if [[ $EMU_HOST == *-macos ]]; then
    EMU_HOST_TAG="darwin-$EMU_ARCH"
    EMU_MAC_ARCH=$EMU_ARCH
    if [[ $EMU_ARCH == aarch64 ]]; then
        EMU_MAC_ARCH=arm64
    elif [[ $(uname -m) == arm64 ]] && ! /usr/bin/arch -x86_64 /usr/bin/true; then
        printf 'Building the Intel emulator on Apple Silicon needs Rosetta for x86-64 build tools.\n' >&2
        exit 1
    fi
    EMU_TAR=gtar
    export EMU_MAC_ARCH MACOSX_DEPLOYMENT_TARGET=12.0 ZERO_AR_DATE=1
    export CC=clang CXX=clang++
elif [[ $EMU_HOST == *-windows ]]; then
    EMU_HOST_TAG="windows-$EMU_ARCH"
    export CC=${CC:-clang-cl.exe} CXX=${CXX:-clang-cl.exe}
else
    mkdir -p "$EMU_COMPONENTS"
    filesystem=$(stat -f -c %T out)
    case "$filesystem" in
        tmpfs | ramfs) printf 'Use a disk-backed build directory.\n' >&2; exit 1 ;;
    esac
    if [[ $component != firmware ]]; then
        export CC=/usr/bin/clang-21 CXX=/usr/bin/clang++-21
    fi
fi
export EMU_HOST EMU_ARCH EMU_COMPONENTS EMU_HOST_LIB EMU_HOST_INCLUDE EMU_HOST_TAG EMU_TAR
mkdir -p "$EMU_COMPONENTS"
export EMU_WORK TMPDIR
EMU_WORK=$(mktemp -d "$root/out/$component.XXXXXXXX")
TMPDIR="$EMU_WORK/tmp"
mkdir -p "$TMPDIR"
SOURCE_DATE_EPOCH=$("${PYTHON:-python3}" -c 'import sys; sys.path.insert(0, "scripts"); from inputs import source_epoch; print(source_epoch())')
export SOURCE_DATE_EPOCH LC_ALL=C TZ=UTC "GIT_CEILING_DIRECTORIES=$EMU_WORK"
case "$component" in
    qt | graphics-* | package)
        host_flags="-ffile-prefix-map=$EMU_WORK=/usr/src/aosstudio-emulator"
        if [[ $EMU_HOST == *-macos ]]; then
            host_flags="-arch $EMU_MAC_ARCH $host_flags"
        elif [[ $EMU_HOST == *-windows ]]; then
            host_flags="-ffile-prefix-map=$(cygpath -m "$EMU_WORK")=/usr/src/aosstudio-emulator"
            if [[ $component != graphics-mesa ]]; then
                host_flags="/clang:$host_flags"
            fi
        elif [[ $EMU_ARCH == x86_64 ]]; then
            host_flags="-march=x86-64 $host_flags"
        fi
        export CFLAGS="${CFLAGS:+$CFLAGS }$host_flags"
        export CXXFLAGS="${CXXFLAGS:+$CXXFLAGS }$host_flags"
        ;;
esac
printf 'Component work directory: %s\n' "$EMU_WORK"
lock="$EMU_COMPONENTS/$component.lock"
if [[ $component == firmware ]]; then
    lock=out/components/firmware.lock
fi
if [[ $EMU_HOST == *-macos ]]; then
    exec lockf -k "$lock" bash "scripts/build-$build_script.sh" "$component"
fi
exec flock "$lock" bash "scripts/build-$build_script.sh" "$component"
