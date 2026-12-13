#!/usr/bin/env bash
set -euo pipefail
vpx_arm64_args=()
if [[ $EMU_ARCH == aarch64 ]]; then
    vpx_arm64_args+=(--disable-neon-dotprod --disable-neon-i8mm)
fi

work="${EMU_WORK:?Set EMU_WORK to the build directory}"
root=$PWD
python=${PYTHON:-python3}
jobs=${JOBS:-8}
source="$work/source/host-libraries"
stage="$work/stage/windows-host-libraries"
prebuilts="$stage/prebuilts"
tag="windows_msvc-$EMU_ARCH"
common="$prebuilts/common"
notices="$stage/licenses"
compiler=$(dirname "$(command -v "$CC")")
toolchain=$(cygpath -m "$compiler")
prefix_map="-ffile-prefix-map=$(cygpath -m "$work")=/usr/src/aosstudio-emulator"
platform=x64
msbuild_arch=amd64
vpx_arch=x86_64
pixman_sse2=on
if [[ $EMU_ARCH == aarch64 ]]; then
    platform=ARM64
    msbuild_arch=arm64
    vpx_arch=arm64
    pixman_sse2=off
fi
vs=$(cygpath -u "${VSINSTALLDIR:?Initialize the Visual Studio build environment}")
msbuild="$vs/MSBuild/Current/Bin/$msbuild_arch/MSBuild.exe"
vc_targets="$vs/MSBuild/Microsoft/VC/v180"
test -x "$msbuild"
test -s "$vc_targets/Microsoft.Cpp.Default.props"

"$python" scripts/inputs.py windows-host-libraries "$work/source"
mkdir -p "$notices" "$work"/{x264,vpx,ffmpeg,e2fsprogs}
export TEMP TMP
TEMP=$(cygpath -w "$TMPDIR")
TMP=$TEMP

x264="$common/x264/$tag"
(
    cd "$work/x264"
    cat > cl <<'CL'
#!/usr/bin/env bash
MSYS2_ARG_CONV_EXCL=/MD exec clang-cl.exe -fuse-ld=lld /MD "$@"
CL
    chmod +x cl
    if ! CC="$PWD/cl" AR=llvm-lib.exe LD=lld-link.exe RANLIB=: \
        "$source/x264/configure" --prefix="$x264" --host="$EMU_ARCH-w64-mingw32" \
            --enable-static --disable-cli --disable-asm --disable-opencl; then
        cat config.log >&2
        exit 1
    fi
    # x264's AArch64 dispatch assumes that NEON assembly is present.
    if [[ $EMU_ARCH == aarch64 ]]; then
        grep -q '^#define ARCH_AARCH64 1$' config.h
        sed -i '/^#define ARCH_AARCH64 1$/d' config.h
    fi
    make -j "$jobs"
    make install
)
install -m644 "$source/x264/COPYING" "$notices/x264.txt"

vpx="$common/libvpx/$tag"
(
    cd "$work/vpx"
    # The generated Make targets scan dependencies with GCC-style flags.
    unset CC CXX
    # libvpx includes its configure arguments in the static library.
    "$source/libvpx/configure" --prefix=/usr/local --target="$vpx_arch-win64-vs17" \
        --as=nasm --enable-static --disable-shared --disable-examples --disable-tools \
        --disable-docs --disable-unit-tests "${vpx_arm64_args[@]}"
    make -j "$jobs" NO_LAUNCH_DEVENV=1
    project=$(find . -maxdepth 2 -type f -name vpx.vcxproj -print -quit)
    test -n "$project"
    if [[ $EMU_ARCH == x86_64 ]]; then
        "$python" "$(cygpath -m "$root/scripts/windows-vpx-options.py")" "$(cygpath -m "$project")"
    fi
    MSYS2_ARG_CONV_EXCL='*' "$msbuild" "$(cygpath -m "$project")" /nologo "/m:$jobs" \
        "/p:VCTargetsPath=$(cygpath -m "$vc_targets")/" \
        /p:Configuration=Release "/p:Platform=$platform" /p:PlatformToolset=v145 \
        /p:CLToolExe=clang-cl.exe "/p:CLToolPath=$toolchain" \
        /p:LibToolExe=llvm-lib.exe "/p:LibToolPath=$toolchain"
    lib=$(find . -type f -name vpxmd.lib -print -quit)
    test -n "$lib"
    install -D -m644 "$lib" "$vpx/lib/libvpx.lib"
    mkdir -p "$vpx/include/vpx"
    install -m644 "$source/libvpx/vpx/"*.h "$vpx/include/vpx/"
)
install -m644 "$source/libvpx/LICENSE" "$notices/libvpx.txt"
install -m644 "$source/libvpx/PATENTS" "$notices/libvpx-patents.txt"

ffmpeg="$common/ffmpeg/$tag"
(
    cd "$work/ffmpeg"
    mkdir -p media/lib media/include
    install -m644 "$x264/lib/libx264.lib" media/lib/
    install -m644 "$vpx/lib/libvpx.lib" media/lib/vpx.lib
    cp -a "$x264/include/." "$vpx/include/." media/include/
    # FFmpeg includes its configure arguments in the static libraries.
    export MSYS2_ARG_CONV_EXCL=-clang:
    CFLAGS="-clang:$prefix_map" "$source/ffmpeg/configure" --prefix=/usr/local \
        --target-os=win64 --arch="$EMU_ARCH" --toolchain=msvc --enable-cross-compile \
        --cc=clang-cl.exe --cxx=clang-cl.exe --ld=lld-link.exe --ar=llvm-lib.exe \
        --pkg-config=false '--extra-cflags=-MD -Imedia/include' \
        --extra-ldflags=-libpath:media/lib \
        --enable-static --disable-shared --disable-doc --disable-programs --enable-gpl \
        --disable-asm --disable-avdevice --disable-filters --enable-avresample \
        --enable-libx264 --enable-libvpx --disable-xlib --disable-autodetect \
        --disable-network --disable-muxers --enable-muxer=gif,webm,webm_chunk,webm_dash_manifest \
        --disable-demuxers --enable-demuxer=matroska,mov,webm_dash_manifest \
        --disable-protocols --enable-protocol=file --disable-encoders \
        --enable-encoder=gif,libvpx_vp9,vorbis --disable-decoders \
        --enable-decoder=gif,libvpx_vp9,vorbis,hevc,h264
    grep -qx '#define CONFIG_LIBVPX_VP9_ENCODER 1' config.h
    grep -qx '#define CONFIG_LIBVPX_VP9_DECODER 1' config.h
    make -j "$jobs" ARFLAGS=-nologo 'AR_O=-out:$@' RANLIB=:
    make install DESTDIR="$work/ffmpeg-install"
    mkdir -p "${ffmpeg%/*}"
    mv "$work/ffmpeg-install/usr/local" "$ffmpeg"
    for file in "$ffmpeg/lib/"libav*.a "$ffmpeg/lib/"libsw*.a; do
        if [[ -f "$file" ]]; then mv -- "$file" "${file%.a}.lib"; fi
    done
)
install -m644 "$source/ffmpeg/LICENSE.md" "$notices/ffmpeg.md"
install -m644 "$source/ffmpeg/COPYING.GPLv2" "$notices/ffmpeg-GPL-2.0.txt"

pixman="$prebuilts/qemu-android-deps/$tag"
make -C "$source/pixman/pixman" -f Makefile.win32 -j "$jobs" \
    CC=clang-cl.exe AR=llvm-lib.exe CFLAGS=-FIintrin.h CFG=release MMX=off SSE2="$pixman_sse2" SSSE3=off
mkdir -p "$pixman/include/pixman-1"
install -m644 "$source/pixman/pixman/"pixman{,-version}.h "$pixman/include/pixman-1/"
install -D -m644 "$source/pixman/pixman/release/pixman-1.lib" "$pixman/lib/libpixman-1.lib"
install -m644 "$source/pixman/COPYING" "$notices/pixman.txt"

e2fsprogs="$source/e2fsprogs"
for change in e2fsprogs-windows-buffered-io e2fsprogs-windows-native-tools; do
    patch --batch --forward --fuzz=0 -p1 -d "$e2fsprogs" < "patches/$change.patch"
done
(
    cd "$work/e2fsprogs"
    CC="$EMU_ARCH-w64-mingw32-clang" AR=llvm-ar RANLIB=llvm-ranlib \
        CFLAGS="-O2 $prefix_map" \
        LDFLAGS="-static -Wl,--no-insert-timestamp" \
        "$e2fsprogs/configure" --build="$("$e2fsprogs/config/config.guess")" \
        --host="$EMU_ARCH-w64-mingw32" --enable-libblkid --enable-libuuid --disable-nls \
        --disable-uuidd --disable-e2initrd-helper --disable-defrag --disable-fuse2fs
    make -j"$jobs" subs
    for library in et uuid blkid e2p ext2fs support; do
        make -j"$jobs" -C "lib/$library"
    done
    make -j"$jobs" -C e2fsck e2fsck
    make -j"$jobs" -C misc tune2fs
    make -j"$jobs" -C resize resize2fs
    tools="$common/e2fsprogs/$tag/sbin"
    mkdir -p "$tools"
    install -m755 e2fsck/e2fsck.exe misc/tune2fs.exe resize/resize2fs.exe "$tools/"
)
install -m644 "$e2fsprogs/NOTICE" "$notices/e2fsprogs.txt"

xml="$common/libxml2/$tag"
MSYS2_ARG_CONV_EXCL=-DCMAKE_INSTALL_SYSCONFDIR= \
    cmake -S "$source/libxml2" -B "$work/libxml2" -GNinja -DCMAKE_BUILD_TYPE=MinSizeRel \
    "-DCMAKE_C_COMPILER=$(cygpath -m "$(command -v clang-cl.exe)")" \
    -DBUILD_SHARED_LIBS=OFF -DLIBXML2_WITH_ICONV=OFF -DLIBXML2_WITH_ICU=OFF \
    -DLIBXML2_WITH_PROGRAMS=OFF -DLIBXML2_WITH_PYTHON=OFF -DLIBXML2_WITH_TESTS=OFF \
    -DCMAKE_INSTALL_SYSCONFDIR=/etc \
    "-DCMAKE_INSTALL_PREFIX=$(cygpath -m "$xml")"
cmake --build "$work/libxml2" --parallel "$jobs"
cmake --install "$work/libxml2"
cp -a "$xml/include/libxml2/libxml" "$xml/include/"
install -m644 "$xml/lib/libxml2s.lib" "$xml/lib/libxml2.lib"
install -m644 "$source/libxml2/Copyright" "$notices/libxml2.txt"

bash scripts/archive-component.sh "$work/stage" "$work/windows-host-libraries.tar.zst" windows-host-libraries
mv -f "$work/windows-host-libraries.tar.zst" "$EMU_COMPONENTS/"
