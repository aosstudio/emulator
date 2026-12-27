#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
work="${EMU_WORK:?Set EMU_WORK to the build directory}"
src="$work/source"
parts="$work/parts"
qemu="$src/external/qemu"
build="$work/build"
host_libraries="$work/host-libraries"
prefix="$host_libraries/usr/local"
prebuilts="$src/prebuilts/android-emulator-build"
jobs=${JOBS:-$(nproc)}
python=${PYTHON:-python3}
host_lib=$EMU_HOST_LIB
host_tag=$EMU_HOST_TAG
overlay=${EMU_HOST_OVERLAY:-}

mkdir -p "$parts"
"$EMU_TAR" --zstd -xf out/components/firmware.tar.zst -C "$parts"
components=(qt netsim graphics-angle graphics-swiftshader-gles graphics-swiftshader-vulkan graphics-vulkan)
if [[ $EMU_HOST != *-macos ]]; then
    components+=(graphics-mesa)
fi
for component in "${components[@]}"; do
    archive="$EMU_COMPONENTS/$component.tar.zst"
    if [[ ! -s "$archive" ]]; then
        printf 'Missing or empty component archive: %s\n' "$archive" >&2
        exit 1
    fi
    "$EMU_TAR" --zstd -xf "$archive" -C "$parts"
done
"$python" scripts/inputs.py core "$src"
export GIT_CEILING_DIRECTORIES="$src"

for change in optional-bundled-demo-assets guard-tcmalloc-packaging linux-util-link-item \
    host-third-party-build-notices protobuf-utf8-range-notice option-system-lavapipe-runtime \
    glibc-strlcpy system-shared-libuuid \
    memory-watch-stdint linux-native-driver-cxx-runtime qemu-device-tree-source-libfdt \
    netsim-os-utils-stdint headless-pulse-const-signatures \
    qemu-guard-optional-tcmalloc-hooks system-shared-libunwind \
    deterministic-license-notices qemu-native-arm64 qemu-trace-header-suffix system-shared-libvpx \
    qemu-help-links qemu-local-crash-dumps qemu-local-bug-report; do
    patch -t -p1 -d "$qemu" < "$root/patches/$change.patch"
done
if [[ $EMU_HOST == *-macos ]]; then
    "$python" scripts/inputs.py macos "$src"
    if [[ $EMU_HOST == aarch64-macos ]]; then
        "$python" scripts/inputs.py macos_lld "$work"
    fi
    patch -t -p1 -d "$qemu" < patches/qemu-macos-system-libraries.patch
    patch -t -p1 -d "$qemu" < patches/qemu-macos-dock-icon.patch
    patch -t -p1 -d "$src/hardware/google/gfxstream" < patches/gfxstream-astc-target-isa.patch
else
    patch -t -p1 -d "$qemu" < patches/system-shared-libxml2.patch
    patch -t -p1 -d "$qemu" < patches/qemu-wayland-presentation.patch
    patch -t -p1 -d "$src/hardware/google/gfxstream" < patches/gfxstream-check-dmabuf-export.patch
fi
if [[ $EMU_HOST == *-windows ]]; then
    exec bash scripts/build-package-windows.sh
fi
if [[ $EMU_HOST == *-linux-* ]]; then
    patch --batch --forward --fuzz=0 -p1 -d "$qemu" < patches/qemu-wayland-desktop-entry.patch
    patch --batch --forward --fuzz=0 -p1 -d "$src/hardware/google/gfxstream" \
        < patches/gfxstream-angle-rgba-readback.patch
fi
if [[ $EMU_ARCH == aarch64 ]]; then
    patch -t -p1 -d "$qemu" < patches/qemu-camera-dimension-casts.patch
    if [[ $EMU_HOST != *-macos ]]; then
        patch -t -p1 -d "$qemu" < patches/qemu-arm64-tcg.patch
    fi
fi
musl=OFF
vpx_suffix=a
if [[ $EMU_HOST == *-musl ]]; then
    bash scripts/glib-musl-config.sh "$src/external/glib/os/linux/config.h"
    patch --batch --binary -p1 -d "$qemu" < patches/qt-alpine-system-x11.patch
    patch -t -p1 -d "$qemu" < patches/qemu-musl-no-malloc-trim.patch
    patch -t -p1 -d "$qemu" < patches/qemu-netsim-musl-backtrace.patch
    patch -t -p1 -d "$qemu" < patches/qemu-breakpad-musl-no-stabs.patch
    patch -t -p1 -d "$qemu" < patches/qemu-crashpad-musl-largefile.patch
    patch -t -p1 -d "$qemu" < patches/qemu-waterfall-musl-stdio.patch
    patch -t -p1 -d "$qemu" < patches/qemu-musl-posix-interfaces.patch
    patch -t -p1 -d "$qemu" < patches/qemu-vfio-libgen.patch
    sed -i -e 's/TIXML_FSEEK fseeko64/TIXML_FSEEK fseeko/' \
        -e 's/TIXML_FTELL ftello64/TIXML_FTELL ftello/' \
        "$qemu/android/third_party/modem-simulator/tinyxml2/tinyxml2.cpp"
    musl=ON
    vpx_suffix=so
fi
patch -t -p1 -d "$src/external/webrtc/third_party" < patches/webrtc-local-cmake-notices.patch

mkdir -p "$prefix" "$work/media"
build_make='make'
configure_host=()
ffmpeg_host=()
if [[ $EMU_HOST == *-macos ]]; then
    build_make=gmake
    build_arch=$(uname -m)
    if [[ $build_arch == arm64 ]]; then
        build_arch=aarch64
    fi
    configure_host=("--build=$build_arch-apple-darwin" "--host=$EMU_ARCH-apple-darwin")
    ffmpeg_host=("--arch=$EMU_MAC_ARCH" --target-os=darwin)
    export LDFLAGS="${LDFLAGS:+$LDFLAGS }-arch $EMU_MAC_ARCH -Wl,-reproducible"
    mkdir -p "$work/libvpx" "$work/e2fsprogs" "$prefix/sbin"
    (
        cd "$work/libvpx"
        # libvpx includes its configure command in the library.
        "$src/host-libraries/libvpx/configure" --target="$EMU_MAC_ARCH-darwin20-gcc" \
            --prefix=/usr/local --enable-pic --disable-examples --disable-tools \
            --disable-docs --disable-unit-tests --disable-shared
        "$build_make" -j "$jobs"
        "$build_make" install DESTDIR="$host_libraries"
        sed -i '' "s|^prefix=/usr/local\$|prefix=\${pcfiledir}/../..|" "$prefix/lib/pkgconfig/vpx.pc"
    )
    (
        cd "$work/e2fsprogs"
        "$src/host-libraries/e2fsprogs/configure" ${configure_host[@]+"${configure_host[@]}"} \
            --prefix=/usr/local --sysconfdir=/etc --enable-libuuid --enable-libblkid --disable-nls --disable-uuidd \
            --disable-e2initrd-helper --disable-defrag --disable-fuse2fs
        "$build_make" -j "$jobs" libs
        "$build_make" -j "$jobs" -C e2fsck e2fsck
        "$build_make" -j "$jobs" -C misc mke2fs tune2fs
        "$build_make" -j "$jobs" -C resize resize2fs
        install -m 755 e2fsck/e2fsck misc/mke2fs misc/tune2fs resize/resize2fs "$prefix/sbin/"
        ln -s e2fsck "$prefix/sbin/fsck.ext4"
        ln -s mke2fs "$prefix/sbin/mkfs.ext4"
    )
fi
x264_options=()
if [[ $EMU_HOST == *-macos ]]; then
    x264_options+=("--host=$EMU_ARCH-apple-darwin")
fi
if [[ $EMU_ARCH == x86_64 ]]; then
    x264_options+=(--disable-asm)
fi
(
    cd "$src/host-libraries/x264"
    ./configure --prefix="$prefix" --enable-pic --extra-cflags=-fPIC \
        ${x264_options[@]+"${x264_options[@]}"} --disable-cli --enable-static
    "$build_make" -j "$jobs"
    "$build_make" install
)
export PKG_CONFIG_PATH="$prefix/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
(
    cd "$work/media"
    # FFmpeg embeds the configure arguments in its libraries.
    "$src/host-libraries/ffmpeg/configure" --prefix=/usr/local --cc="$CC" \
        ${ffmpeg_host[@]+"${ffmpeg_host[@]}"} --pkg-config-flags=--static --extra-cflags=-O3 --extra-libs=-ldl \
        --enable-static --disable-shared --disable-doc --disable-programs --enable-gpl \
        --disable-asm --disable-avdevice --disable-filters --enable-avresample \
        --enable-libx264 --enable-libvpx --disable-xlib --enable-pic --disable-autodetect \
        --disable-network --disable-muxers --enable-muxer=gif,webm,webm_chunk,webm_dash_manifest \
        --disable-demuxers --enable-demuxer=matroska,mov,webm_dash_manifest \
        --disable-protocols --enable-protocol=file --disable-encoders \
        --enable-encoder=gif,libvpx_vp9,vorbis --disable-decoders \
        --enable-decoder=gif,libvpx_vp9,vorbis,hevc,h264
    grep -qx '#define CONFIG_LIBVPX_VP9_ENCODER 1' config.h
    grep -qx '#define CONFIG_LIBVPX_VP9_DECODER 1' config.h
    "$build_make" -j "$jobs"
    "$build_make" install DESTDIR="$host_libraries"
)
mkdir "$work/pixman"
(
    cd "$work/pixman"
    "$src/host-libraries/pixman/configure" --prefix="$prefix" --enable-static \
        ${configure_host[@]+"${configure_host[@]}"} --disable-shared --with-pic --disable-gtk
    "$build_make" -C pixman -j "$jobs"
    "$build_make" -C pixman install
)

mkdir -p "$prebuilts/qt" "$prebuilts/common"
ln -s "$parts/qt" "$prebuilts/qt/$host_tag"
ln -s "$parts/qt" "$prebuilts/qt/$host_tag-nowebengine"
cp -a "$parts/graphics/common/." "$prebuilts/common/"
virtualscene="$prebuilts/common/virtualscene"
"$python" scripts/inputs.py virtualscene "$virtualscene"
mkdir -p "$virtualscene/default"
install -m 644 assets/virtualscene/default{,360}.{jpg,mp4} "$virtualscene/default/"
ln -s "$src/external/angle/include" "$prebuilts/common/ANGLE/$host_tag/include"
ln -s "$src/external/angle/src/libShaderTranslator/ShaderTranslator.h" \
    "$prebuilts/common/ANGLE/$host_tag/include/ShaderTranslator.h"
mkdir -p "$prebuilts/common/netsim/$host_tag"
install -m 755 "$parts/netsim/netsimd" "$prebuilts/common/netsim/$host_tag/"
mkdir -p "$prebuilts/common/virglrenderer/$host_tag/include"
ln -s "$src/external/virglrenderer/src" "$prebuilts/common/virglrenderer/$host_tag/include/virgl"

media_libs() {
    name=$1
    shift
    target="$prebuilts/common/$name/$host_tag"
    mkdir -p "$target/lib"
    ln -s "$prefix/include" "$target/include"
    for lib in "$@"; do
        ln -s "$prefix/lib/lib$lib.a" "$target/lib/"
    done
}
media_libs x264 x264
media_libs ffmpeg avutil avformat avcodec swresample avfilter swscale
if [[ $EMU_HOST == *-macos ]]; then
    media_libs libvpx vpx
else
    vpx="$prebuilts/common/libvpx/$host_tag"
    vpx_root=
    if [[ -n "$overlay" && -f "$overlay$host_lib/libvpx.$vpx_suffix" ]]; then
        vpx_root="$overlay"
    fi
    mkdir -p "$vpx/lib"
    ln -s "$vpx_root/usr/include" "$vpx/include"
    ln -s "$vpx_root$host_lib/libvpx.$vpx_suffix" "$vpx/lib/"
    unwind="$prebuilts/common/libunwind/$host_tag"
    unwind_headers=$EMU_HOST_INCLUDE
    if [[ -n "$overlay" && -f "$overlay$unwind_headers/libunwind.h" ]]; then
        unwind_headers="$overlay$unwind_headers"
    fi
    mkdir -p "$unwind"
    ln -s "$unwind_headers" "$unwind/include"
fi
mkdir -p "$prebuilts/qemu-android-deps/$host_tag/lib"
ln -s "$prefix/lib/libpixman-1.a" "$prebuilts/qemu-android-deps/$host_tag/lib/"
mkdir -p "$prebuilts/qemu-android-deps/$host_tag/include"
ln -s "$prefix/include/pixman-1" "$prebuilts/qemu-android-deps/$host_tag/include/"
e2fs="$prebuilts/common/e2fsprogs/$host_tag"
mkdir -p "$e2fs"/{lib,include,sbin}
if [[ $EMU_HOST == *-macos ]]; then
    fs_tools="$prefix/sbin"
    platform=(-DCMAKE_PROJECT_INCLUDE="$root/scripts/darwin-system-deps.cmake"
        "-DCMAKE_OSX_ARCHITECTURES=$EMU_MAC_ARCH" -DCMAKE_OSX_DEPLOYMENT_TARGET=12.0
        "-DCMAKE_OSX_SYSROOT=$(xcrun --sdk macosx --show-sdk-path)"
        "-DCMAKE_C_FLAGS_RELEASE=-O3 -DNDEBUG -g0"
        "-DCMAKE_CXX_FLAGS_RELEASE=-O3 -DNDEBUG -g0")
    qt_opengl=libQt6OpenGLAndroidEmu.6.dylib
    install_strip=()
else
    fs_tools=
    ln -s /usr/include/uuid "$e2fs/include/uuid"
    if [[ -f "$host_lib/libuuid.a" ]]; then
        ln -s "$host_lib/libuuid.a" "$e2fs/lib/"
    fi
    gallium=("$parts/graphics/common/gles_llvmpipe"/libgallium-*.so)
    [[ ${#gallium[@]} -eq 1 && -f "${gallium[0]}" ]]
    platform=(-DCMAKE_PROJECT_INCLUDE="$root/scripts/linux-system-deps.cmake"
        -DOPTION_SYSTEM_LAVAPIPE_RUNTIME=ON "-DLLVMPIPE_GALLIUM_LIBRARY=${gallium[0]##*/}")
    qt_opengl=libQt6OpenGLAndroidEmu.so.6
    install_strip=(--strip)
fi
for program in e2fsck fsck.ext4 mkfs.ext4 resize2fs tune2fs; do
    if [[ -n $fs_tools ]]; then
        path="$fs_tools/$program"
    else
        path=$(command -v "$program")
    fi
    ln -s "$path" "$e2fs/sbin/"
done
install -m 644 "$parts/firmware/roms/"* "$qemu/pc-bios/"

qemu_targets=(qemu-system-aarch64 qemu-system-aarch64-headless)
if [[ $EMU_ARCH == x86_64 ]]; then
    qemu_targets=(qemu-system-x86_64 qemu-system-x86_64-headless "${qemu_targets[@]}")
fi
version=$(jq -er '.version' locks/sources.json)
cmake -S "$qemu" -B "$build" -GNinja -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_BUILD_RPATH_USE_ORIGIN=ON \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.10 -DAOSP_ROOT="$src" \
    -DCMAKE_MODULE_PATH="$qemu/android/build/cmake" \
    "${platform[@]}" \
    -DAOS_MUSL="$musl" -DAOS_EMULATOR_ARCH="$EMU_ARCH" \
    -DFETCHCONTENT_FULLY_DISCONNECTED=ON -DFLATBUFFERS_INSTALL=OFF \
    -DOPTION_BAZEL=OFF -DOPTION_BUNDLE_DEMO_ASSETS=OFF -DOPTION_MINBUILD=ON \
    -DOPTION_CRASHUPLOAD=NONE -DQTWEBENGINE=OFF -DWEBRTC=OFF \
    -DOPTION_SDK_TOOLS_REVISION="$version" -DOPTION_SDK_TOOLS_BUILD_NUMBER=0
emulator_targets=(emulator emulator-check qemu-img mksdcard crashreport crashpad_handler qsn
    nimble_bridge emulator_make_ext4fs android-emu-shared gfxstream_backend)
# Upstream omits image_converter when cross-compiling from Apple Silicon to Intel.
if [[ $EMU_HOST != x86_64-macos ]] || ninja -C "$build" -t query image_converter >/dev/null 2>&1; then
    emulator_targets+=(image_converter)
fi
cmake --build "$build" --parallel "$jobs" --target "${emulator_targets[@]}" "${qemu_targets[@]}"
product="$work/install/emulator"
cmake --install "$build" --prefix "$product" --component Unspecified ${install_strip[@]+"${install_strip[@]}"}
install -m 755 "$parts/qt/lib/$qt_opengl" "$product/lib64/qt/lib/"
for component in qt netsim graphics firmware; do
    mkdir -p "$product/licenses/$component"
    cp -a "$parts/$component/licenses/." "$product/licenses/$component/"
done
install -m 644 "$parts/netsim/LICENSE" "$product/licenses/netsim/LICENSE"
mkdir -p "$product/licenses/virtualscene"
install -m 644 assets/virtualscene/ATTRIBUTION.md "$product/licenses/virtualscene/"
install -m 644 "$qemu/COPYING" "$product/licenses/virtualscene/GPL-2.0.txt"
if [[ $EMU_HOST == *-macos ]]; then
    for library in "$product/lib64/qt/lib/"*.6.5.3.dylib; do
        ln -s "${library##*/}" "${library%.5.3.dylib}.dylib"
    done
    mkdir -p "$product/licenses/host-libraries"
    install -m 644 "$src/host-libraries/libvpx/LICENSE" "$product/licenses/host-libraries/libvpx.txt"
    install -m 644 "$src/host-libraries/libvpx/PATENTS" "$product/licenses/host-libraries/libvpx-patents.txt"
    install -m 644 "$src/host-libraries/e2fsprogs/NOTICE" "$product/licenses/host-libraries/e2fsprogs.txt"
    while IFS= read -r -d '' binary; do
        if [[ $(lipo -archs "$binary" 2>/dev/null) != "$EMU_MAC_ARCH" ]]; then
            continue
        fi
        # Strip debug records with Apple's tool before signing the staged file.
        xcrun strip -S "$binary"
        case "${binary##*/}" in
            emulator)
                # Sign outside the install tree so codesign treats the launcher as a standalone Mach-O.
                cp -p "$binary" "$work/emulator"
                codesign --force --sign - --timestamp=none "$work/emulator"
                mv -f "$work/emulator" "$binary"
                ;;
            qemu-system-* | emulator-check)
                codesign --force --sign - --timestamp=none \
                    --entitlements "$qemu/entitlements.plist" "$binary"
                ;;
            *) codesign --force --sign - --timestamp=none "$binary" ;;
        esac
    done < <(find "$product" -type f -perm -100 -print0)
    sed -i '' 's/^Pkg.Desc=.*/Pkg.Desc=AOSStudio Emulator/' "$product/source.properties"
else
    qt_runtime="$product/lib64/qt"
    install -m 644 "$qemu/android/images/emulator_icon_256.png" "$product/emulator-icon.png"
    install -m 755 "$parts/qt/lib/"libQt6Wayland{Client,EglClientHwIntegration}AndroidEmu.so.6 \
        "$qt_runtime/lib/"
    for plugin in platforms/libqwayland-generic platforms/libqwayland-egl \
        wayland-graphics-integration-client/libqt-plugin-wayland-egl \
        wayland-shell-integration/libxdg-shell \
        wayland-decoration-client/libbradient; do
        install -D -m 755 "$parts/qt/plugins/${plugin}AndroidEmu.so" \
            "$qt_runtime/plugins/${plugin}AndroidEmu.so"
    done
    sed -i 's/^Pkg.Desc=.*/Pkg.Desc=AOSStudio Emulator/' "$product/source.properties"
    "$python" scripts/linux_runtime.py "$product"
fi
"$python" scripts/package.py "$product"
