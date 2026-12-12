#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
work="${EMU_WORK:?Set EMU_WORK to the build directory}"
python=${PYTHON:-python3}
jobs=${JOBS:-$(nproc)}
sandbox_work=/work
sandbox_python=/usr/bin/python3
go_os=linux
go_extension=tar.gz
cxx_runtime=-lstdc++
registry_scheme=file://
executable_suffix=
spawn_strategy=processwrapper-sandbox,local
version_command='python3 scripts/version_stamp.py'
if [[ $EMU_HOST == *-macos ]]; then
    sandbox_work=$work
    sandbox_python=$(command -v "$python")
    go_os=darwin
    cxx_runtime=-lc++
elif [[ $EMU_HOST == *-windows ]]; then
    sandbox_work=$(cygpath -m "$work")
    sandbox_python=$(cygpath -m "$(command -v "$python")")
    go_os=windows
    go_extension=zip
    registry_scheme=file:///
    executable_suffix=.exe
    spawn_strategy=local
    version_command="$sandbox_python scripts/version_stamp.py"
fi
"$python" scripts/inputs.py netsim "$work/source"
"$python" scripts/inputs.py netsim_bootstrap "$work"
"$python" scripts/inputs.py netsim_dist "$work/dist"
if [[ $EMU_HOST == *-musl ]]; then
    "$python" scripts/inputs.py netsim_musl_source "$work/source"
    "$python" scripts/inputs.py netsim_musl_dist "$work/dist"

    glib_registry=$work/source/build/bazel/registry/modules/glib/2.82.2.bcr.5.aemu
    glib_config=$glib_registry/overlay/config.h-linux
    bash scripts/glib-musl-config.sh "$glib_config"
    integrity=$("$python" -c 'import base64, hashlib, sys; print(base64.b64encode(hashlib.sha256(sys.stdin.buffer.read()).digest()).decode())' < "$glib_config")
    jq --arg integrity "sha256-$integrity" '.overlay["config.h-linux"] = $integrity' \
        "$glib_registry/source.json" > "$glib_registry/source.json.tmp"
    mv "$glib_registry/source.json.tmp" "$glib_registry/source.json"
elif [[ $EMU_HOST == *-windows ]]; then
    patch -f -F 0 -p1 -d "$work/source/tools/rootcanal" \
        < patches/netsim-rootcanal-windows-headers.patch
    glib_registry=$work/source/build/bazel/registry/modules/glib/2.82.2.bcr.5.aemu
    glib_patch=netsim-glib-windows-gnulib-header.patch
    cp "patches/$glib_patch" "$glib_registry/patches/"
    grpc_registry=$work/source/registry/modules/grpc/1.81.1
    grpc_patch=netsim-grpc-windows-system-includes.patch
    mkdir -p "$grpc_registry/patches"
    cp "patches/$grpc_patch" "$grpc_registry/patches/"
    "$python" - "$glib_registry" "$glib_patch" "$grpc_registry" "$grpc_patch" <<'PYTHON'
from base64 import b64encode
from hashlib import sha256
import json
from pathlib import Path
import sys

for directory, patch_name, strip in (
    (sys.argv[1], sys.argv[2], 0),
    (sys.argv[3], sys.argv[4], 1),
):
    registry = Path(directory)
    manifest = registry / "source.json"
    entry = json.loads(manifest.read_text(encoding="utf-8"))
    entry["patch_strip"] = strip
    digest = sha256((registry / "patches" / patch_name).read_bytes()).digest()
    entry.setdefault("patches", {})[patch_name] = "sha256-" + b64encode(digest).decode("ascii")
    manifest.write_text(json.dumps(entry, indent=4) + "\n", encoding="utf-8", newline="\n")
PYTHON
fi

cares_version=1.34.9
cares=c-ares-$cares_version
tar -xzf "$work/dist/$cares.tar.gz" -C "$work"
cp -a "$work/source/registry/modules/c-ares/$cares_version/overlay/." "$work/$cares/"

mkdir -p "$work/jdk" "$work/home" "$work/stage/netsim"
tar -xzf "$work/jdk.tar.gz" -C "$work/jdk"
if [[ $EMU_HOST == *-musl ]]; then
    # The Linux Bazel upstream executable (and its workers) need glibc.
    # https://github.com/bazelbuild/bazel/issues/5891
    tar --ignore-zeros --warning=no-unknown-keyword -xOzf "$work/bazel.apk" usr/bin/bazel > "$work/bazel"
fi
chmod 755 "$work/bazel$executable_suffix"

rust_target="$EMU_ARCH-unknown-linux-${EMU_HOST##*-}"
go_arch=amd64
go_reference=.netsim_bootstrap.go.sha256
if [[ $EMU_ARCH == aarch64 ]]; then
    go_arch=arm64
    go_reference=.netsim_native.go_arm64.sha256
fi
if [[ $EMU_HOST == *-macos ]]; then
    rust_target="$EMU_ARCH-apple-darwin"
    go_reference=".netsim_native.go_darwin_$EMU_ARCH.sha256"
elif [[ $EMU_HOST == *-windows ]]; then
    rust_target="$EMU_ARCH-pc-windows-msvc"
    go_reference=".netsim_native.go_windows_$EMU_ARCH.sha256"
fi
go_archive="go1.22.4.$go_os-$go_arch.$go_extension"
"$python" - "$go_reference" "$work/dist/$go_archive" "$go_arch" "$go_os" <<'PYTHON'
import json
from pathlib import Path
import sys

reference, archive_path, arch, system = sys.argv[1:]
archive = Path(archive_path)
entry = json.loads(Path("locks/sources.json").read_text(encoding="utf-8"))
for key in reference.removeprefix(".").split("."):
    entry = entry[key]
download = {
    "filename": archive.name,
    "os": system,
    "arch": arch,
    "version": "go1.22.4",
    "sha256": entry,
    "size": archive.stat().st_size,
    "kind": "archive",
}
versions = [{"version": "go1.22.4", "stable": True, "files": [download]}]
archive.with_name("versions.json").write_text(
    json.dumps(versions, indent=2) + "\n", encoding="utf-8", newline="\n"
)
PYTHON
cat > "$work/downloader.cfg" <<'INNER'
rewrite (go\.dev|golang\.google\.cn)/dl/\?mode=json&include=all http://127.0.0.1:39837/versions.json
INNER
# shellcheck disable=SC2016
printf 'rewrite static\.rust-lang\.org/dist/(?:2026-03-26/)?((?:rustc|cargo|rust-std|rustfmt|clippy|llvm-tools)-1\.94\.1-%s\.tar\.xz) http://127.0.0.1:39837/$1\n' \
    "$rust_target" >> "$work/downloader.cfg"

toolchain=(
    --host_platform=@host_platform//:host --platforms=@host_platform//:host
    --repo_env=BAZEL_DO_NOT_DETECT_CPP_TOOLCHAIN=1
)
if [[ $EMU_HOST != x86_64-linux-gnu ]]; then
    patch -t -p1 -d "$work/source/tools/netsim" < patches/netsim-native-toolchain.patch
    netsimd_link=--@rules_rust//rust/settings:experimental_per_crate_rustc_flag=//src/daemon:netsimd@-Clink-arg=
    cat > "$work/source/tools/netsim/native-toolchain.MODULE.bazel" <<INNER
rust = use_extension("@rules_rust//rust:extensions.bzl", "rust")
rust.toolchain(versions = ["1.94.1"], rustfmt_version = "1.94.1", extra_target_triples = [])
INNER
    if [[ $EMU_HOST != *-windows ]]; then
        cat >> "$work/source/tools/netsim/native-toolchain.MODULE.bazel" <<INNER
rust.repository_set(
    name = "aosstudio_native",
    exec_triple = "$rust_target",
    target_triple = "$rust_target",
    versions = ["1.94.1"],
    rustfmt_version = "1.94.1",
)
INNER
    fi
    cat >> "$work/source/tools/netsim/native-toolchain.MODULE.bazel" <<INNER
use_repo(rust, "rust_toolchains")

local_runtime_repo = use_repo_rule("@rules_python//python/local_toolchains:repos.bzl", "local_runtime_repo")
local_runtime_toolchains_repo = use_repo_rule("@rules_python//python/local_toolchains:repos.bzl", "local_runtime_toolchains_repo")
local_runtime_repo(name = "aosstudio_python", interpreter_path = "$sandbox_python", on_failure = "fail")
local_runtime_toolchains_repo(name = "aosstudio_python_toolchains", default_runtimes = ["aosstudio_python"])
INNER
    toolchain=(
        "--extra_toolchains=@rust_toolchains//:aosstudio_native__${rust_target}__stable,@aosstudio_python_toolchains//:all"
        "--repo_env=CC=$CC" "--repo_env=CXX=$CXX"
        --cxxopt=-std=c++20 --host_cxxopt=-std=c++20
        "${netsimd_link}$cxx_runtime"
    )
    if [[ $EMU_HOST == *-macos ]]; then
        # Prefer the Apple toolchain so Bazel recognizes the entire Xcode SDK.
        # https://github.com/bazelbuild/apple_support#bazel-toolchain-selection
        cat >> "$work/source/tools/netsim/native-toolchain.MODULE.bazel" <<'INNER'

bazel_dep(name = "apple_support", version = "1.24.2")
apple_cc = use_extension("@apple_support//crosstool:setup.bzl", "apple_cc_configure_extension")
use_repo(apple_cc, "local_config_apple_cc_toolchains")
INNER
        toolchain+=(
            --extra_toolchains=@local_config_apple_cc_toolchains//:all
            --macos_minimum_os=12.0 --repo_env=BAZEL_ALLOW_NON_APPLICATIONS_XCODE=1
            --action_env=DEVELOPER_DIR --repo_env=DEVELOPER_DIR
            --action_env=MACOSX_DEPLOYMENT_TARGET --repo_env=MACOSX_DEPLOYMENT_TARGET
            # Preserve aligned LINKEDIT data when rustc loads proc macros.
            # https://github.com/rust-lang/rust/issues/157750
            --@rules_rust//rust/settings:extra_exec_rustc_flag=-Cstrip=none
            --@rules_rust//rust/settings:extra_rustc_flag=-Cstrip=none
        )
    elif [[ $EMU_HOST == *-windows ]]; then
        windows_cpu=x64
        if [[ $EMU_ARCH == aarch64 ]]; then
            windows_cpu=arm64
        fi
        llvm_root=$(cygpath -m "$(dirname "$(dirname "$(command -v "$CXX")")")")
        vs_vc=$(cygpath -m "$VSINSTALLDIR/VC")
        windows_sdk=${WindowsSDKVersion:?Initialize the Visual Studio build environment}
        cat >> "$work/source/tools/netsim/native-toolchain.MODULE.bazel" <<'INNER'

cc_configure = use_extension("@rules_cc//cc:extensions.bzl", "cc_configure_extension")
use_repo(cc_configure, "local_config_cc")
INNER
        cat >> "$work/source/tools/netsim/BUILD" <<INNER

platform(
    name = "win",
    constraint_values = [
        "@platforms//os:windows",
        "@platforms//cpu:$EMU_ARCH",
        "@rules_cc//cc/private/toolchain:clang-cl",
    ],
)
INNER
        toolchain=(
            "--extra_toolchains=@rust_toolchains//:all,@aosstudio_python_toolchains//:all,@local_config_cc//:cc-toolchain-${windows_cpu}_windows-clang-cl"
            --host_platform=//:win --platforms=//:win --extra_execution_platforms=//:win
            "--repo_env=BAZEL_LLVM=$llvm_root" "--repo_env=BAZEL_VC=$vs_vc"
            "--repo_env=BAZEL_WINSDK_FULL_VERSION=${windows_sdk//\\/}"
            --cxxopt=/std:c++20 --host_cxxopt=/std:c++20 --features=compiler_param_file
            --enable_runfiles
            --@rules_rust//cargo/settings:incompatible_runfiles_cargo_manifest_dir
            "${netsimd_link}/timestamp:${SOURCE_DATE_EPOCH:?}"
            "${netsimd_link}/debug:none"
        )
    elif [[ $EMU_ARCH == aarch64 ]]; then
        patch --batch -p1 -d "$work/source/third_party/libslirp" < patches/netsim-libslirp-linux-ping.patch
        # Clang emits calls to the AArch64 outlined atomic helpers in libgcc.
        # https://github.com/rust-lang/rust/issues/81808
        toolchain+=("${netsimd_link}-lgcc")
    fi
    if [[ $EMU_HOST == *-musl ]]; then
        patch --batch -p1 -d "$work/source/tools/netsim" < patches/netsim-rustix-musl.patch
        mkdir -p "$work/rules-rust"
        tar -xzf "$work/dist/rules_rust-0.69.0.tar.gz" -C "$work/rules-rust"
        patch --batch -p1 -d "$work/rules-rust" < patches/rules-rust-native-musl-stdlib.patch
        cat >> "$work/source/tools/netsim/native-toolchain.MODULE.bazel" <<'INNER'

new_local_repository = use_repo_rule("@bazel_tools//tools/build_defs/repo:local.bzl", "new_local_repository")
new_local_repository(
    name = "aosstudio_linux_raw_sys",
    path = "../../external/rust/android-crates-io/crates/linux-raw-sys",
    build_file_content = """
load("@rules_rust//rust:defs.bzl", "rust_library")

rust_library(
    name = "linux-raw-sys",
    srcs = glob(["src/**/*.rs"]),
    crate_root = "src/lib.rs",
    crate_features = ["general", "if_ether", "ioctl", "net", "netlink", "no_std", "xdp"],
    edition = "2021",
    visibility = ["//visibility:public"],
)
""",
)
INNER
        # Proc macros must share the host musl allocator with rustc.
        # https://github.com/rust-lang/rust/issues/149371
        toolchain+=(
            --override_module=rules_rust=/work/rules-rust
            "${netsimd_link}-lintl"
            --@rules_rust//rust/settings:extra_rustc_flag=-Ctarget-feature=-crt-static
            --@rules_rust//rust/settings:extra_rustc_flag=-Clink-self-contained=no
            --@rules_rust//rust/settings:extra_exec_rustc_flag=-Ctarget-feature=-crt-static
            --@rules_rust//rust/settings:extra_exec_rustc_flag=-Clink-self-contained=no
        )
    fi
fi

distdirs=("--distdir=$sandbox_work/dist")
for folder in "$work"/dist/*/; do
    if [[ -f "$folder/download" ]]; then
        path=${folder%/}
        distdirs+=("--distdir=$sandbox_work/dist/${path##*/}")
    fi
done
if [[ $EMU_HOST == *-macos ]]; then
    sandbox=(/usr/bin/sandbox-exec -p '
        (version 1)
        (allow default)
        (deny network*)
        (allow network-bind network-inbound (local ip "localhost:*"))
        (allow network-outbound (remote ip "localhost:*"))
    ' /usr/bin/env "HOME=$work/home" "JAVA_HOME=$work/jdk")
elif [[ $EMU_HOST == *-windows ]]; then
    bazel_shell=$(cygpath -m "$(command -v bash)")
    sandbox=(env "JAVA_HOME=$sandbox_work/jdk" "BAZEL_SH=$bazel_shell" 'MSYS2_ARG_CONV_EXCL=*')
else
    system=(--ro-bind /usr /usr)
    for directory in /bin /sbin /lib /lib64; do
        if [[ -L $directory ]]; then
            system+=(--symlink "$(readlink "$directory")" "$directory")
        elif [[ -d $directory ]]; then
            system+=(--ro-bind "$directory" "$directory")
        fi
    done
    sandbox=(bwrap --unshare-all --die-with-parent --new-session --clearenv
        "${system[@]}"
        --ro-bind-try /etc/ld.so.cache /etc/ld.so.cache
        --ro-bind-try /etc/alternatives /etc/alternatives --proc /proc --dev /dev
        --bind "$work" /work --ro-bind "$work/source" /work/source
        --bind "$work/tmp" /tmp
        --setenv HOME /work/home --setenv PATH /usr/bin:/bin
        --setenv JAVA_HOME /work/jdk --setenv LC_ALL C.UTF-8 --setenv TZ UTC
        --setenv SOURCE_DATE_EPOCH "${SOURCE_DATE_EPOCH:?}" --)
fi

bazel_output="$work/bazel-output"
sandbox_output="$sandbox_work/bazel-output"
if [[ $EMU_HOST == *-windows ]]; then
    # Cargo's child processes retain the Windows limit on working directory length.
    # https://github.com/bazelbuild/rules_rust/issues/2520
    bazel_output=$(mktemp -d "$root/out/b.XXXX")
    sandbox_output=$(cygpath -m "$bazel_output")
fi

# The inner shell expands the mirror process ID.
# shellcheck disable=SC2016
"${sandbox[@]}" /bin/bash -c '
      set -euo pipefail
      work=$1
      python=$2
      executable_suffix=$3
      output=$4
      shift 4
      startup=()
      if [[ $executable_suffix == .exe ]]; then
          startup+=(--windows_enable_symlinks)
      fi
      cd "$work/source/tools/netsim"
      "$python" -m http.server 39837 --bind 127.0.0.1 --directory "$work/dist" >"$work/mirror.log" 2>&1 &
      mirror_pid=$!
      trap '\''kill "$mirror_pid" 2>/dev/null || true'\'' EXIT
      "$work/bazel$executable_suffix" "${startup[@]}" --batch --output_user_root="$work/bazel-state" \
        --output_base="$output" --nosystem_rc --nohome_rc --noworkspace_rc "$@"
    ' shell "$sandbox_work" "$sandbox_python" "$executable_suffix" "$sandbox_output" build \
    --registry="$registry_scheme$sandbox_work/source/tools/netsim/registry" \
    --registry="$registry_scheme$sandbox_work/source/build/bazel/registry" \
    --registry="$registry_scheme$sandbox_work/source/registry" "${distdirs[@]}" \
    --lockfile_mode=off --downloader_config="$sandbox_work/downloader.cfg" \
    --override_module="c-ares=$sandbox_work/$cares" \
    --incompatible_autoload_externally=+cc_library,+cc_binary,+cc_test,+proto_library,+objc_library,+cc_proto_library,+sh_binary,+sh_test,+sh_library \
    "${toolchain[@]}" \
    --@rules_rust//rust/settings:experimental_use_allocator_libraries_with_mangled_symbols \
    --@rules_rust//rust/settings:extra_rustc_env=RUSTC_BOOTSTRAP=1 \
    --@rules_rust//rust/settings:extra_exec_rustc_env=RUSTC_BOOTSTRAP=1 \
    --@rules_python//python/config_settings:bootstrap_impl=script \
    --define=grpc_no_xds=true --define=GRPC_ALLOW_EXCEPTIONS=0 --define=absl=1 \
    --experimental_convenience_symlinks=ignore \
    --spawn_strategy="$spawn_strategy" --jobs="$jobs" -c opt \
    --workspace_status_command="$version_command" \
    //src/daemon:netsimd

binaries=()
while IFS= read -r binary; do
    binaries+=("$binary")
done < <(find "$bazel_output/execroot" -type f -path "*/bin/src/daemon/netsimd$executable_suffix")
test "${#binaries[@]}" -eq 1
stage="$work/stage/netsim"
install -m 0755 "${binaries[0]}" "$stage/netsimd$executable_suffix"
"$stage/netsimd$executable_suffix" --version
install -m 644 "$work/source/tools/netsim/LICENSE" "$stage/LICENSE"
mkdir -p "$stage/licenses"
for repository in abseil-cpp boringssl c-ares grpc protobuf zlib; do
    if [[ $EMU_HOST == *-windows ]]; then
        source=$(realpath "$bazel_output/external/$repository+")
    else
        location=$(readlink "$bazel_output/external/$repository+")
        source="$work${location#"$sandbox_work"}"
    fi
    for notice in "$source"/{LICENSE*,COPYING*,NOTICE*,COPYRIGHT*}; do
        if [[ -f "$notice" ]]; then
            mkdir -p "$stage/licenses/$repository"
            install -m 644 "$notice" "$stage/licenses/$repository/${notice##*/}"
        fi
    done
done
mkdir -p "$stage/licenses/libslirp" "$stage/licenses/casimir"
install -m 644 "$work/source/third_party/libslirp/COPYRIGHT" \
    "$stage/licenses/libslirp/COPYRIGHT"
install -m 644 "$work/source/packages/modules/Nfc/libnfc-nci/tools/casimir/LICENSE" \
    "$stage/licenses/casimir/LICENSE"
while IFS= read -r -d '' manifest; do
    directory=${manifest%/*}
    notice_dir="$stage/licenses/${directory#"$work/source/"}"
    for notice in "$directory"/{LICENSE*,COPYING*,NOTICE*,UNLICENSE*}; do
        if [[ -f "$notice" ]]; then
            mkdir -p "$notice_dir"
            cp -L -- "$notice" "$notice_dir/"
        fi
    done
done < <(find "$work/source/external/rust" "$work/source/third_party/rust" -name Cargo.toml -print0)
bash scripts/archive-component.sh "$work/stage" "$work/netsim.tar.zst" netsim
mv -f "$work/netsim.tar.zst" "$EMU_COMPONENTS/netsim.tar.zst"
