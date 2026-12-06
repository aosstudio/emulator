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
host_tag="linux-$EMU_ARCH"
overlay=${EMU_HOST_OVERLAY:-}

mkdir -p "$parts"
tar --zstd -xf out/components/firmware.tar.zst -C "$parts"
for component in qt netsim graphics-angle graphics-swiftshader-gles \
    graphics-swiftshader-vulkan graphics-vulkan graphics-mesa; do
    archive="$EMU_COMPONENTS/$component.tar.zst"
    if [[ ! -s "$archive" ]]; then
        printf 'Missing or empty component archive: %s\n' "$archive" >&2
        exit 1
    fi
    tar --zstd -xf "$archive" -C "$parts"
done
"$python" scripts/inputs.py core "$src"
export CC=/usr/bin/clang-21 CXX=/usr/bin/clang++-21
export GIT_CEILING_DIRECTORIES="$src"

for change in optional-bundled-demo-assets guard-tcmalloc-packaging linux-util-link-item \
    host-third-party-build-notices protobuf-utf8-range-notice option-system-lavapipe-runtime \
    glibc-strlcpy system-shared-libuuid system-shared-libxml2 \
    memory-watch-stdint linux-native-driver-cxx-runtime qemu-device-tree-source-libfdt \
    netsim-os-utils-stdint headless-pulse-const-signatures \
    qemu-guard-optional-tcmalloc-hooks system-shared-libunwind gfxstream-honor-angle-parser-option \
    deterministic-license-notices qemu-native-arm64 qemu-trace-header-suffix system-shared-libvpx; do
    patch --batch -p1 -d "$qemu" < "$root/patches/$change.patch"
done
if [[ $EMU_ARCH == aarch64 ]]; then
    patch --batch -p1 -d "$qemu" < patches/qemu-camera-dimension-casts.patch
    patch --batch -p1 -d "$qemu" < patches/qemu-arm64-tcg.patch
fi
musl=OFF
vpx_suffix=a
if [[ $EMU_HOST == *-musl ]]; then
    bash scripts/glib-musl-config.sh "$src/external/glib/os/linux/config.h"
    patch --batch --binary -p1 -d "$qemu" < patches/qt-alpine-system-x11.patch
    patch --batch -p1 -d "$qemu" < patches/qemu-musl-no-malloc-trim.patch
    patch --batch -p1 -d "$qemu" < patches/qemu-netsim-musl-backtrace.patch
    patch --batch -p1 -d "$qemu" < patches/qemu-breakpad-musl-no-stabs.patch
    patch --batch -p1 -d "$qemu" < patches/qemu-crashpad-musl-largefile.patch
    patch --batch -p1 -d "$qemu" < patches/qemu-waterfall-musl-stdio.patch
    patch --batch -p1 -d "$qemu" < patches/qemu-musl-posix-interfaces.patch
    patch --batch -p1 -d "$qemu" < patches/qemu-vfio-libgen.patch
    sed -i -e 's/TIXML_FSEEK fseeko64/TIXML_FSEEK fseeko/' \
        -e 's/TIXML_FTELL ftello64/TIXML_FTELL ftello/' \
        "$qemu/android/third_party/modem-simulator/tinyxml2/tinyxml2.cpp"
    musl=ON
    vpx_suffix=so
fi
patch --batch -p1 -d "$src/external/webrtc/third_party" < patches/webrtc-local-cmake-notices.patch

mkdir -p "$prefix" "$work/media"
x264_asm=()
if [[ $EMU_ARCH == x86_64 ]]; then
    x264_asm+=(--disable-asm)
fi
(
    cd "$src/host-libraries/x264"
    ./configure --prefix="$prefix" --enable-pic --extra-cflags=-fPIC \
        "${x264_asm[@]}" --disable-cli --enable-static
    make -j "$jobs"
    make install
)
export PKG_CONFIG_PATH="$prefix/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
(
    cd "$work/media"
    # FFmpeg embeds the configure arguments in its libraries.
    "$src/host-libraries/ffmpeg/configure" --prefix=/usr/local --cc="$CC" \
        --pkg-config-flags=--static --extra-cflags=-O3 --extra-libs=-ldl \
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
    make -j "$jobs"
    make install DESTDIR="$host_libraries"
)
mkdir "$work/pixman"
(
    cd "$work/pixman"
    "$src/host-libraries/pixman/configure" --prefix="$prefix" --enable-static \
        --disable-shared --with-pic --disable-gtk
    make -C pixman -j "$jobs"
    make -C pixman install
)

mkdir -p "$prebuilts/qt" "$prebuilts/common"
ln -s "$parts/qt" "$prebuilts/qt/$host_tag"
ln -s "$parts/qt" "$prebuilts/qt/$host_tag-nowebengine"
cp -a "$parts/graphics/common/." "$prebuilts/common/"
ln -s "$src/external/angle/include" "$prebuilts/common/ANGLE/$host_tag/include"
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
mkdir -p "$prebuilts/qemu-android-deps/$host_tag/lib"
ln -s "$prefix/lib/libpixman-1.a" "$prebuilts/qemu-android-deps/$host_tag/lib/"
mkdir -p "$prebuilts/qemu-android-deps/$host_tag/include"
ln -s "$prefix/include/pixman-1" "$prebuilts/qemu-android-deps/$host_tag/include/"
e2fs="$prebuilts/common/e2fsprogs/$host_tag"
mkdir -p "$e2fs"/{lib,include,sbin}
ln -s /usr/include/uuid "$e2fs/include/uuid"
if [[ -f "$host_lib/libuuid.a" ]]; then
    ln -s "$host_lib/libuuid.a" "$e2fs/lib/"
fi
for program in e2fsck fsck.ext4 mkfs.ext4 resize2fs tune2fs; do
    path=$(command -v "$program")
    ln -s "$path" "$e2fs/sbin/"
done
install -m 644 "$parts/firmware/roms/"* "$qemu/pc-bios/"
gallium=("$parts/graphics/common/gles_llvmpipe"/libgallium-*.so)
[[ ${#gallium[@]} -eq 1 && -f "${gallium[0]}" ]]

qemu_targets=(qemu-system-aarch64 qemu-system-aarch64-headless)
if [[ $EMU_ARCH == x86_64 ]]; then
    qemu_targets=(qemu-system-x86_64 qemu-system-x86_64-headless "${qemu_targets[@]}")
fi
cmake -S "$qemu" -B "$build" -GNinja -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_BUILD_RPATH_USE_ORIGIN=ON \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.10 -DAOSP_ROOT="$src" \
    -DCMAKE_MODULE_PATH="$qemu/android/build/cmake" \
    -DCMAKE_PROJECT_INCLUDE="$root/scripts/linux-system-deps.cmake" \
    -DAOS_MUSL="$musl" -DAOS_EMULATOR_ARCH="$EMU_ARCH" \
    -DFETCHCONTENT_FULLY_DISCONNECTED=ON -DFLATBUFFERS_INSTALL=OFF \
    -DOPTION_BAZEL=OFF -DOPTION_BUNDLE_DEMO_ASSETS=OFF -DOPTION_MINBUILD=ON \
    -DUSE_ANGLE_SHADER_PARSER=OFF -DOPTION_SYSTEM_LAVAPIPE_RUNTIME=ON \
    -DLLVMPIPE_GALLIUM_LIBRARY="${gallium[0]##*/}" \
    -DOPTION_CRASHUPLOAD=NONE -DQTWEBENGINE=OFF -DWEBRTC=OFF \
    -DOPTION_SDK_TOOLS_REVISION=37.3.10 -DOPTION_SDK_TOOLS_BUILD_NUMBER=0
cmake --build "$build" --parallel "$jobs" --target \
    emulator emulator-check qemu-img mksdcard crashreport crashpad_handler qsn \
    nimble_bridge emulator_make_ext4fs android-emu-shared gfxstream_backend image_converter \
    "${qemu_targets[@]}"
product="$work/install/emulator"
cmake --install "$build" --prefix "$product" --component Unspecified --strip
install -m 755 "$parts/qt/lib/libQt6OpenGLAndroidEmu.so.6" "$product/lib64/qt/lib/"
for component in qt netsim graphics firmware; do
    mkdir -p "$product/licenses/$component"
    cp -a "$parts/$component/licenses/." "$product/licenses/$component/"
done
install -m 644 "$parts/netsim/LICENSE" "$product/licenses/netsim/LICENSE"
sed -i 's/^Pkg.Desc=.*/Pkg.Desc=AOSStudio Emulator/' "$product/source.properties"
"$python" scripts/package.py "$product"
