#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
umask 022
component=$1
case "$component" in
    qt | netsim | firmware | package) build_script=$component ;;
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
export EMU_HOST EMU_ARCH EMU_COMPONENTS EMU_HOST_LIB EMU_HOST_INCLUDE
mkdir -p "$EMU_COMPONENTS"
filesystem=$(stat -f -c %T out)
case "$filesystem" in
    tmpfs | ramfs) printf 'Use a disk-backed build directory.\n' >&2; exit 1 ;;
esac
export EMU_WORK TMPDIR
EMU_WORK=$(mktemp -d "$root/out/$component.XXXXXXXX")
TMPDIR="$EMU_WORK/tmp"
mkdir -p "$TMPDIR"
SOURCE_DATE_EPOCH=$(jq -er '.source_date_epoch' locks/sources.json)
export SOURCE_DATE_EPOCH LC_ALL=C TZ=UTC "GIT_CEILING_DIRECTORIES=$EMU_WORK"
case "$component" in
    qt | graphics-* | package)
        host_flags="-ffile-prefix-map=$EMU_WORK=/usr/src/aosstudio-emulator"
        if [[ $EMU_ARCH == x86_64 ]]; then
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
exec flock "$lock" bash "scripts/build-$build_script.sh" "$component"
