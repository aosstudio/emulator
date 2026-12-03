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
mkdir -p out/components
case "$(findmnt -n -o FSTYPE -T out)" in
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
        host_flags="-march=x86-64 -ffile-prefix-map=$EMU_WORK=/usr/src/aosstudio-emulator"
        export CFLAGS="${CFLAGS:+$CFLAGS }$host_flags"
        export CXXFLAGS="${CXXFLAGS:+$CXXFLAGS }$host_flags"
        ;;
esac
printf 'Component work directory: %s\n' "$EMU_WORK"
exec flock "out/$component.lock" bash "scripts/build-$build_script.sh" "$component"
