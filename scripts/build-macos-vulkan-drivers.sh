#!/usr/bin/env bash
set -euo pipefail

build=$1
vulkan=$2
licenses="$3/macos-vulkan"
python=${PYTHON:-python3}
jobs=${JOBS:-$(nproc)}
src="$build/source"
mvk="$src/moltenvk"
mkdir -p "$mvk" "$vulkan/icds" "$licenses"
# Fetch the pinned revision directly when producing the source archive.
mvk_url=$(jq -er '.macos_moltenvk.url' locks/sources.json)
mvk_revision=$(jq -er '.macos_moltenvk.revision' locks/sources.json)
git init --quiet --bare "$build/moltenvk.git"
git -C "$build/moltenvk.git" -c protocol.allow=never -c protocol.https.allow=always \
    fetch --no-tags --depth=1 "$mvk_url" "$mvk_revision"
test "$(git -C "$build/moltenvk.git" rev-parse FETCH_HEAD)" = "$mvk_revision"
git -C "$build/moltenvk.git" -c tar.umask=0022 archive "$mvk_revision" | tar -x -C "$mvk"
"$python" scripts/inputs.py macos_vulkan_drivers "$src"

# The Google fork's Xcode projects build SPIRV-Cross and SPIRV-Tools from source.
# The template only supplies generated grammar tables for the Xcode project.
unzip -qo "$mvk/Templates/spirv-tools/build.zip" -d "$mvk/External/SPIRV-Tools"
patch -t -p1 -d "$mvk" < patches/moltenvk-archive-revision.patch
# shellcheck disable=SC2016
settings=(-destination 'generic/platform=macOS' -configuration Release -jobs "$jobs"
    ARCHS=arm64 ONLY_ACTIVE_ARCH=NO MACOSX_DEPLOYMENT_TARGET=12.0 CODE_SIGNING_ALLOWED=NO
    GCC_GENERATE_DEBUGGING_SYMBOLS=NO
    'OTHER_LDFLAGS=$(inherited) -Wl,-reproducible,-S')
(
    cd "$mvk"
    xcodebuild build -project ExternalDependencies.xcodeproj -scheme ExternalDependencies-macOS \
        -derivedDataPath "$mvk/External/build/Intermediates/macOS" SKIP_PACKAGING=Y "${settings[@]}"
    PROJECT_DIR="$mvk" CONFIGURATION=Release bash Scripts/create_ext_lib_xcframeworks.sh
    ln -s Release "$mvk/External/build/Latest"
    xcodebuild build -project MoltenVKPackaging.xcodeproj -scheme MoltenVK-macOS-dylib \
        -derivedDataPath "$build/moltenvk" "MVK_GIT_REV=$mvk_revision" "${settings[@]}"
)
install_icd() {
    local dylib=$1 manifest=$2 name=$3
    local file="${dylib##*/}"
    install -m 755 "$dylib" "$vulkan/icds/$file"
    xcrun install_name_tool -id "@rpath/$file" "$vulkan/icds/$file"
    codesign --force --sign - --timestamp=none "$vulkan/icds/$file"
    jq --arg library "./$file" '.ICD.library_path = $library' "$manifest" > "$vulkan/icds/$name"
}
install_icd "$build/moltenvk/Build/Products/Release/libMoltenVK.dylib" \
    "$mvk/MoltenVK/icd/MoltenVK_icd.json" MoltenVK_icd.json

cmake_options=(-GNinja -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64
    -DCMAKE_OSX_DEPLOYMENT_TARGET=12.0 -DCMAKE_POLICY_VERSION_MINIMUM=3.10)
# Keep Lavapipe's embedded LLVM target independent of the build host's Darwin release.
cmake -S "$src/llvm-project/llvm" -B "$build/llvm" "${cmake_options[@]}" \
    -DLLVM_HOST_TRIPLE=arm64-apple-darwin \
    -DLLVM_TARGETS_TO_BUILD=AArch64 -DLLVM_BUILD_LLVM_DYLIB=OFF \
    -DLLVM_INCLUDE_TESTS=OFF -DLLVM_INCLUDE_BENCHMARKS=OFF -DLLVM_INCLUDE_EXAMPLES=OFF \
    -DLLVM_ENABLE_ZSTD=OFF -DLLVM_ENABLE_LIBXML2=OFF -DLLVM_ENABLE_LIBEDIT=OFF
# Meson's llvm-config check enumerates all static archives.
ninja -C "$build/llvm" -t targets all | sed -nE 's/^(lib\/libLLVM.*\.a):.*/\1/p' > "$build/llvm-archives"
xargs ninja -C "$build/llvm" -j "$jobs" llvm-config < "$build/llvm-archives"

export PATH="$vulkan:$PATH"

meson_driver() (
    local name=$1 driver=$2 minimum=$3 llvm_config=$4
    shift 4
    export MACOSX_DEPLOYMENT_TARGET="$minimum"
    export CFLAGS="${CFLAGS:+$CFLAGS }-mmacosx-version-min=$minimum" CXXFLAGS="${CXXFLAGS:+$CXXFLAGS }-mmacosx-version-min=$minimum"
    export CC=/usr/bin/clang CXX=/usr/bin/clang++ OBJC=/usr/bin/clang OBJCXX=/usr/bin/clang++
    export OBJCFLAGS="$CFLAGS" OBJCXXFLAGS="$CXXFLAGS"
    export LDFLAGS="${LDFLAGS:+$LDFLAGS }-Wl,-reproducible,-S"
    export PYTHONPATH="$src/python${PYTHONPATH:+:$PYTHONPATH}"
    printf "[binaries]\npython3 = '''%s'''\nllvm-config = '''%s'''\n" \
        "$(command -v "$python")" "$llvm_config" > "$build/$name.ini"
    meson setup "$build/$name" "$src/mesa" --buildtype=release --wrap-mode=nodownload \
        --native-file "$build/$name.ini" --prefix=/usr/local --libdir=lib \
        -Dplatforms=macos "-Dvulkan-drivers=$driver" -Dgallium-drivers= -Dopengl=false \
        -Degl=disabled -Dglx=disabled -Dgbm=disabled -Dllvm=enabled \
        -Dzstd=disabled -Dvalgrind=disabled -Dlibunwind=disabled "$@"
    meson compile -C "$build/$name" -j "$jobs"
    meson install -C "$build/$name" --destdir "$build/$name-install" --strip
)
meson_driver lavapipe swrast 12.0 "$build/llvm/bin/llvm-config" -Dshared-llvm=disabled -Dcpp_rtti=false
lvp="$build/lavapipe-install/usr/local"
install_icd "$lvp/lib/libvulkan_lvp.dylib" "$lvp/share/vulkan/icd.d/lvp_icd.aarch64.json" lvp_icd.json

# These Homebrew binaries generate Metal shaders during the build.
# Keep their paths private to the build, including when Ninja is launched through a system shell.
tools="$src/tools"
llvm="$tools/llvm"
translator="$tools/spirv-llvm-translator"
libclc="$tools/libclc"
z3="$tools/z3"
zstd="$(brew --prefix zstd)"
tool_libs=("$llvm/lib" "$translator/lib" "$z3/lib" "$zstd/lib")
for binary in "$llvm/bin/llvm-config" "$llvm/bin/clang-23" \
    "$llvm/lib/"*.dylib "$translator/lib/"*.dylib "$z3/lib/"*.dylib; do
    [[ -f $binary && ! -L $binary ]] || continue
    if [[ $binary == *.dylib ]]; then
        xcrun install_name_tool -id "$binary" "$binary"
    fi
    while read -r dependency _; do
        case "$dependency" in
            @@HOMEBREW_PREFIX@@/* | @rpath/*)
                for dir in "${tool_libs[@]}"; do
                    file="$dir/${dependency##*/}"
                    if [[ -f $file ]]; then
                        xcrun install_name_tool -change "$dependency" "$file" "$binary"
                        break
                    fi
                done
                ;;
        esac
    done < <(otool -L "$binary" | tail -n +2)
    codesign --force --sign - --timestamp=none "$binary"
done

spirv="$mvk/External/SPIRV-Tools"
cmake -S "$spirv" -B "$build/spirv" "${cmake_options[@]}" \
    "-DSPIRV-Headers_SOURCE_DIR=$spirv/external/spirv-headers" \
    -DSPIRV_SKIP_EXECUTABLES=ON -DSPIRV_SKIP_TESTS=ON -DBUILD_SHARED_LIBS=OFF
cmake --build "$build/spirv" --parallel "$jobs" --target SPIRV-Tools-opt SPIRV-Tools-link
pkgconfig="$build/pkgconfig"
mkdir -p "$pkgconfig"
sed "s|^prefix=.*|prefix=$translator|" "$translator/lib/pkgconfig/LLVMSPIRVLib.pc" > "$pkgconfig/LLVMSPIRVLib.pc"
sed "s|^libexecdir=.*|libexecdir=$libclc/share/clc|" "$libclc/share/pkgconfig/libclc.pc" > "$pkgconfig/libclc.pc"
cat > "$pkgconfig/SPIRV-Tools.pc" <<EOF
Name: SPIRV-Tools
Description: SPIRV-Tools used by the Mesa shader generator
Version: 2025.2
Libs: $build/spirv/source/opt/libSPIRV-Tools-opt.a $build/spirv/source/link/libSPIRV-Tools-link.a $build/spirv/source/libSPIRV-Tools.a
Cflags: -I$spirv/include
EOF
PKG_CONFIG_PATH="$pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}" PATH="$llvm/bin:$PATH" \
    meson_driver kosmickrisp kosmickrisp 26.0 "$llvm/bin/llvm-config" -Dmesa-clc-bundle-headers=enabled
kk="$build/kosmickrisp-install/usr/local"
install_icd "$kk/lib/libvulkan_kosmickrisp.dylib" \
    "$kk/share/vulkan/icd.d/kosmickrisp_mesa_icd.aarch64.json" libkosmickrisp_icd.json

mkdir -p "$licenses/mesa" "$licenses/llvm" "$licenses/moltenvk"
install -m 644 "$src/mesa/docs/license.rst" "$licenses/mesa/license.rst"
cp -a "$src/mesa/licenses" "$licenses/mesa/"
install -m 644 "$src/llvm-project/llvm/LICENSE.TXT" "$licenses/llvm/LICENSE.TXT"
install -m 644 "$mvk/LICENSE" "$licenses/moltenvk/LICENSE"
for package in SPIRV-Cross SPIRV-Tools SPIRV-Tools/external/spirv-headers Vulkan-Headers cereal; do
    notice="$licenses/${package##*/}"
    mkdir -p "$notice"
    cp -a "$mvk/External/$package"/LICENSE* "$notice/"
done
