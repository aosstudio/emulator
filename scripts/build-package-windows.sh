#!/usr/bin/env bash
set -euo pipefail

work="${EMU_WORK:?Set EMU_WORK to the build directory}"
src="$work/source"
qemu="$src/external/qemu"
build="$work/build"
parts="$work/parts"
prebuilts="$src/prebuilts/android-emulator-build"
common="$prebuilts/common"
python=${PYTHON:-python3}
jobs=${JOBS:-8}
tag="windows_msvc-$EMU_ARCH"
sdk_arch=x64
if [[ $EMU_ARCH == aarch64 ]]; then sdk_arch=arm64; fi

dependencies="$EMU_COMPONENTS/windows-host-libraries.tar.zst"
if [[ ! -s $dependencies ]]; then
    printf 'Supply the Windows host libraries at %s\n' "$dependencies" >&2
    exit 1
fi
"$EMU_TAR" --zstd -xf "$dependencies" -C "$parts"
mkdir -p "$prebuilts/qt/$tag" "$common"
cp -a "$parts/windows-host-libraries/prebuilts/." "$prebuilts/"
cp -a "$parts/qt/." "$prebuilts/qt/$tag/"
cp -a "$parts/graphics/common/." "$common/"
angle="$common/ANGLE/$tag"
mkdir -p "$angle/include" "$angle/lib" "$common/netsim/$tag"
cp -a "$src/external/angle/include/." "$angle/include/"
install -m644 "$src/external/angle/src/libShaderTranslator/ShaderTranslator.h" "$angle/include/"
cp -a "$common/ANGLE/$EMU_HOST_TAG/lib/." "$angle/lib/"
mkdir -p "$common/virglrenderer/$tag/include/virgl"
cp -a "$src/external/virglrenderer/src/." "$common/virglrenderer/$tag/include/virgl/"
install -m755 "$parts/netsim/netsimd.exe" "$common/netsim/$tag/"
install -m644 "$parts/firmware/roms/"* "$qemu/pc-bios/"

virtualscene="$common/virtualscene"
"$python" scripts/inputs.py virtualscene "$virtualscene"
mkdir -p "$virtualscene/default"
install -m644 assets/virtualscene/default{,360}.{jpg,mp4} "$virtualscene/default/"

sdk=$(cygpath -u "${WindowsSdkDir:?Initialize the Visual Studio build environment}")
d3d="$sdk/Redist/D3D/$sdk_arch/d3dcompiler_47.dll"
install -m755 "$d3d" "$common/ANGLE/$EMU_HOST_TAG/lib/"
crt="$(cygpath -u "${VCToolsRedistDir:?Initialize the Visual Studio build environment}")/$sdk_arch/Microsoft.VC145.CRT"
mkdir -p "$common/msvc/2022"
for dll in concrt140 msvcp140 msvcp140_1 msvcp140_2 msvcp140_atomic_wait \
    msvcp140_codecvt_ids vccorlib140 vcruntime140 vcruntime140_1 vcruntime140_threads; do
    install -m755 "$crt/$dll.dll" "$common/msvc/2022/"
done

sed -i 's/\r$//' "$qemu/android/build/cmake/config/emu-qt5-config.cmake"
for change in qemu-windows-qt qemu-windows-e2fsprogs qemu-windows-vulkan-lavapipe-runtime \
    qemu-windows-gfxstream-runtime qemu-windows-system-nasm qemu-windows-breakpad \
    qemu-windows-runtime-symbols qemu-windows-flatc qemu-windows-libxml2; do
    patch --batch --forward --fuzz=0 -p1 -d "$qemu" < "patches/$change.patch"
done

clang=$(command -v "$CC")
compiler=$(dirname -- "$clang")
arm64_options=()
if [[ $EMU_ARCH == aarch64 ]]; then
    patch --batch --forward --fuzz=0 -p1 -d "$src/hardware/google/aemu" \
        < patches/windows-arm64/aemu-setjmp.patch
    patch --batch --forward --fuzz=0 -p1 -d "$src/hardware/google/gfxstream" \
        < patches/windows-arm64/gfxstream-setjmp.patch
    patch --batch --forward --fuzz=0 -p1 -d "$src/external" \
        < patches/emulator-windows-arm64-dependencies.patch
    patch --batch --forward --fuzz=0 -p1 -d "$qemu" \
        < patches/qemu-windows-arm64-whpx.patch
    patch --batch --forward --fuzz=0 -p1 -d "$qemu" \
        < patches/windows-arm64/qemu-msvc-runtime.patch
    resource_dir=$("$compiler/clang.exe" -print-resource-dir)
    builtins="$resource_dir/lib/windows/libclang_rt.builtins-aarch64.a"
    test -s "$builtins"
    arm64_options+=(
        -DCMAKE_OBJECT_PATH_MAX=140
        "-DAOS_WINDOWS_ARM64_BUILTINS=$(cygpath -m "$builtins")"
    )
fi
atl="$(cygpath -u "${VCToolsInstallDir:?Initialize the Visual Studio build environment}")/atlmfc"
if [[ ! -s "$atl/include/atlbase.h" ]]; then
    atl="$PWD/out/inputs/atlmfc"
fi
test -s "$atl/include/atlbase.h"
test -s "$atl/lib/$sdk_arch/atls.lib"

dism_header="$compiler/../include/dismapi.h"
dism_library="$compiler/../$EMU_ARCH-w64-mingw32/lib/libdismapi.a"
test -s "$dism_library"
mkdir -p "$work/dism-include"
# The MinGW header's WINBOOL is the same 32-bit type as the Windows SDK BOOL.
sed -E 's/\bWINBOOL\b/BOOL/g' "$dism_header" > "$work/dism-include/dismapi.h"

export TEMP TMP
TEMP=$(cygpath -w "$TMPDIR")
TMP=$TEMP
version=$(jq -er '.version' locks/sources.json)
cmake -S "$qemu" -B "$build" -GNinja -DCMAKE_BUILD_TYPE=MinSizeRel \
    "${arm64_options[@]}" \
    "-DCMAKE_C_COMPILER=$(cygpath -m "$clang")" \
    "-DCMAKE_CXX_COMPILER=$(cygpath -m "$(command -v "$CXX")")" \
    "-DATL_INCLUDE_DIR=$(cygpath -m "$atl/include")" \
    "-DATL_LIBRARY=$(cygpath -m "$atl/lib/$sdk_arch/atls.lib")" \
    "-DDISMAPI_INCLUDE_DIR=$(cygpath -m "$work/dism-include")" \
    "-DDISMAPI_LIBRARY=$(cygpath -m "$dism_library")" \
    "-DPython_EXECUTABLE=$(cygpath -m "$(command -v "$python")")" \
    "-DPython3_EXECUTABLE=$(cygpath -m "$(command -v "$python")")" \
    "-DCMAKE_MODULE_PATH=$(cygpath -m "$qemu/android/build/cmake")" \
    "-DAOSP_ROOT=$(cygpath -m "$src")" \
    "-DCMAKE_PROJECT_INCLUDE=$(cygpath -am scripts/windows-system-deps.cmake)" \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.10 -DFETCHCONTENT_FULLY_DISCONNECTED=ON \
    -DFLATBUFFERS_INSTALL=OFF \
    -DOPTION_BAZEL=OFF -DOPTION_TCMALLOC=OFF -DOPTION_MINBUILD=ON \
    -DOPTION_BUNDLE_DEMO_ASSETS=OFF -DOPTION_CRASHUPLOAD=NONE -DQTWEBENGINE=OFF -DWEBRTC=OFF \
    -DOPTION_SDK_TOOLS_REVISION="$version" -DOPTION_SDK_TOOLS_BUILD_NUMBER=0

targets=(emulator emulator-check qemu-img mksdcard crashreport crashpad_handler qsn
    nimble_bridge emulator_make_ext4fs android-emu-shared gfxstream_backend
    image_converter qemu-system-aarch64 qemu-system-aarch64-headless)
if [[ $EMU_ARCH == x86_64 ]]; then
    targets+=(qemu-system-x86_64 qemu-system-x86_64-headless)
fi
cmake --build "$build" --parallel "$jobs" --target "${targets[@]}"
product="$work/install/emulator"
cmake --install "$build" --prefix "$product" --component Unspecified
licenses="$product/licenses"
for component in qt netsim graphics firmware; do
    mkdir -p "$licenses/$component"
    cp -a "$parts/$component/licenses/." "$licenses/$component/"
done
mkdir -p "$licenses/host-libraries"
cp -a "$parts/windows-host-libraries/licenses/." "$licenses/host-libraries/"
install -m644 "$parts/netsim/LICENSE" "$licenses/netsim/LICENSE"
install -D -m644 assets/virtualscene/ATTRIBUTION.md "$licenses/virtualscene/ATTRIBUTION.md"
sed -i 's/\r$//' "$licenses/virtualscene/ATTRIBUTION.md"
install -m644 "$qemu/COPYING" "$licenses/virtualscene/GPL-2.0.txt"
sed -i 's/^Pkg.Desc=.*/Pkg.Desc=AOSStudio Emulator/' "$product/source.properties"
"$python" scripts/package.py "$(cygpath -m "$product")"
