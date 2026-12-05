#!/usr/bin/env bash
set -euo pipefail

# GLib's Meson probes leave these glibc-only features disabled on musl.
sed -i -E '/^#define (HAVE_LANGINFO_(ERA|OUTDIGIT|TIME_CODESET)|HAVE_STRTOU?LL_L|STRERROR_R_CHAR_P) 1$/d' "$1"
