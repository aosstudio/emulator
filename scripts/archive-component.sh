#!/usr/bin/env bash
set -euo pipefail

"${EMU_TAR:-tar}" --sort=name --mtime="@${SOURCE_DATE_EPOCH:?}" --format=gnu \
    --owner=0 --group=0 --numeric-owner --mode='u+rwX,go+rX,go-w' \
    -C "$1" -I 'zstd -T2 -3' -cf "$2" "$3"
