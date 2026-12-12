#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
work="${EMU_WORK:?Set EMU_WORK to the build directory}"
src="$work/source"
prefix="$work/vulkan"
stage="$work/stage/graphics"
common="$stage/common"
vulkan="$common/vulkan/$EMU_HOST_TAG"
angle="$common/ANGLE/$EMU_HOST_TAG/lib"
gles="$common/swiftshader/$EMU_HOST_TAG/lib"
jobs=${JOBS:-$(nproc)}
python=${PYTHON:-python3}
component=${1:?Supply a graphics target}
cmake_options=(
    -GNinja -DCMAKE_BUILD_TYPE=Release -DCMAKE_POLICY_VERSION_MINIMUM=3.10
    -DCMAKE_INSTALL_PREFIX="$prefix" -DCMAKE_PREFIX_PATH="$prefix"
    -DCMAKE_BUILD_RPATH_USE_ORIGIN=ON
    -DFETCHCONTENT_FULLY_DISCONNECTED=ON -DUPDATE_DEPS=OFF -DBUILD_TESTS=OFF
)
library_suffix=so
icd_directory=Linux
install_library=(install -s -m 755)
if [[ $EMU_HOST == *-macos ]]; then
    library_suffix=dylib
    icd_directory=Darwin
    install_library=(install -m 755)
    cmake_options+=("-DCMAKE_OSX_ARCHITECTURES=$EMU_MAC_ARCH" -DCMAKE_OSX_DEPLOYMENT_TARGET=12.0)
    if [[ $(uname -m) != "$EMU_MAC_ARCH" ]]; then
        cmake_options+=(-DCMAKE_SYSTEM_NAME=Darwin "-DCMAKE_SYSTEM_PROCESSOR=$EMU_MAC_ARCH")
    fi
elif [[ $EMU_HOST == *-windows ]]; then
    library_suffix=dll
    icd_directory=Windows
    install_library=(install -m 755)
    native_python=$(cygpath -m "$(command -v "$python")")
    cmake_options+=(
        -DCMAKE_BUILD_TYPE=MinSizeRel
        "-DCMAKE_C_COMPILER=$CC" "-DCMAKE_CXX_COMPILER=$CXX"
        "-DCMAKE_C_COMPILER_TARGET=$EMU_ARCH-pc-windows-msvc"
        "-DCMAKE_CXX_COMPILER_TARGET=$EMU_ARCH-pc-windows-msvc"
        "-DCMAKE_SYSTEM_PROCESSOR=$EMU_ARCH"
        "-DPYTHON_EXECUTABLE=$native_python" "-DPython3_EXECUTABLE=$native_python"
    )
fi

apply_one() {
    patch -t -p1 -d "$src/$1" < "$root/patches/$2.patch"
}

use_musl_llvm() {
    apply_one "$1" swiftshader-llvm-musl
    # https://github.com/google/llvm-bazel/issues/132
    sed -i -E '/^#define HAVE_MALLINFO2? 1$/d' "$src/$1/configs/linux/include/llvm/Config/config.h"
}

build_prefix() {
    local name=$1
    shift
    cmake -S "$src/$name" -B "$work/$name" "${cmake_options[@]}" "$@"
    cmake --build "$work/$name" --parallel "$jobs"
    cmake --install "$work/$name" --strip
}

case "$component" in
    graphics-swiftshader-gles | graphics-swiftshader-vulkan)
        if [[ $EMU_HOST == *-linux-* ]] && ! printf '#include <xcb/shm.h>\n' | "$CXX" -x c++ -fsyntax-only -; then
            printf 'SwiftShader requires the libxcb-shm0-dev package.\n' >&2
            exit 1
        fi
        ;;
    graphics-mesa)
        if [[ $EMU_HOST == *-windows ]]; then
            exec bash scripts/build-mesa-windows.sh
        fi
        if ! pkg-config --print-errors --exists expat xxf86vm; then
            printf 'Mesa requires the libexpat1-dev and libxxf86vm-dev packages.\n' >&2
            exit 1
        fi
        if ! mesa_python=$("$python" -c 'import sys; import mako, packaging.version, yaml; print(sys.executable)'); then
            printf 'Install the Mesa host dependencies for the Python selected by PYTHON.\n' >&2
            exit 1
        fi
        ;;
    graphics-angle)
        if [[ $EMU_HOST == *-macos ]]; then
            xcrun --sdk macosx metal --version >/dev/null
        elif [[ $EMU_HOST == *-linux-* ]]; then
            if [[ -n "${EMU_HOST_OVERLAY:-}" ]]; then
                export CPATH="$EMU_HOST_OVERLAY$EMU_HOST_INCLUDE${CPATH:+:$CPATH}"
                export LIBRARY_PATH="$EMU_HOST_OVERLAY$EMU_HOST_LIB${LIBRARY_PATH:+:$LIBRARY_PATH}"
            fi
            if ! pkg-config --print-errors --exists glib-2.0 gmodule-2.0 gobject-2.0 gthread-2.0; then
                printf 'ANGLE requires the libglib2.0-dev package.\n' >&2
                exit 1
            fi
            if ! printf '#include <GL/glx.h>\n' | "$CXX" -x c++ -fsyntax-only -; then
                printf 'ANGLE requires the libgl-dev package and its libglx-dev dependency.\n' >&2
                exit 1
            fi
            if ! printf 'int main() { return 0; }\n' | "$CXX" -x c++ - \
                -latomic -ldl -lpthread -lrt -lX11 -lXi -lXext -lpci -lxcb -o "$work/angle-link-check"; then
                printf 'ANGLE requires linkable X11, XInput, Xext, PCI and XCB development libraries.\n' >&2
                exit 1
            fi
        fi
        ;;
    graphics-vulkan) ;;
    *) printf 'Unknown graphics target %s\n' "$component" >&2; exit 2 ;;
esac

"$python" scripts/inputs.py "$component" "$src"
export CCACHE_DIR="$work/ccache"
mkdir -p "$CCACHE_DIR"

case "$component" in
    graphics-swiftshader-gles)
        gles_options=()
        if [[ $EMU_HOST == aarch64-macos ]]; then
            apply_one swiftshader-gles swiftshader-gles-darwin-arm64
        elif [[ $EMU_HOST == *-musl ]]; then
            use_musl_llvm swiftshader-gles/third_party/llvm-7.0
        elif [[ $EMU_HOST == *-windows ]]; then
            gles_options+=(-DBUILD_SAMPLES=OFF -DBUILD_VULKAN=OFF)
            cmake_options+=(-DCMAKE_SYSTEM_NAME=Windows)
            if [[ $EMU_ARCH == aarch64 ]]; then
                llvm_config="$src/swiftshader-gles/third_party/llvm-7.0/configs/windows/include/llvm/Config"
                sed -i 's/\r$//' "$llvm_config/config.h" "$llvm_config/llvm-config.h"
                apply_one swiftshader-gles swiftshader-gles-windows-arm64-llvm
                apply_one swiftshader-gles swiftshader-gles-windows-arm64-timer
                apply_one swiftshader-gles swiftshader-gles-windows-arm64-jit
            fi
        fi
        mkdir -p "$gles"
        cmake -S "$src/swiftshader-gles" -B "$work/swiftshader-gles" "${cmake_options[@]}" \
            -DCMAKE_POLICY_VERSION_MINIMUM=3.5 ${gles_options[@]+"${gles_options[@]}"}
        cmake --build "$work/swiftshader-gles" --parallel "$jobs" --target libEGL libGLESv2 libGLES_CM
        "${install_library[@]}" "$work/swiftshader-gles"/lib{EGL,GLESv2,GLES_CM}."$library_suffix" "$gles/"
        if [[ $EMU_HOST == *-macos ]]; then
            mkdir -p "$angle"
            for library in EGL GLESv2; do
                install -m 755 "$gles/lib$library.dylib" "$angle/libswiftshader_lib$library.dylib"
            done
        fi
        ;;
    graphics-swiftshader-vulkan)
        if [[ $EMU_HOST == *-musl ]]; then
            use_musl_llvm swiftshader-vulkan/third_party/llvm-10.0
        fi
        mkdir -p "$vulkan/icds" "$angle"
        apply_one swiftshader-vulkan swiftshader-llvm-signals-cstdint
        apply_one swiftshader-vulkan swiftshader-lru-cache-cstdint
        build_type=RelWithDebInfo
        swiftshader_library="libvk_swiftshader.$library_suffix"
        if [[ $EMU_HOST == *-macos ]]; then
            apply_one swiftshader-vulkan swiftshader-darwin-shm-open
            # Keep the intermediate LLVM archive small on macOS.
            build_type=Release
            export LDFLAGS="${LDFLAGS:+$LDFLAGS }-Wl,-reproducible"
        elif [[ $EMU_HOST == *-windows ]]; then
            build_type=MinSizeRel
            swiftshader_library=vk_swiftshader.dll
            # The upstream launcher also wraps rc.exe, which ccache cannot use.
            cmake_options+=(-DCMAKE_SYSTEM_NAME=Windows -DCCACHE_FOUND:FILEPATH=OFF)
            if [[ $EMU_ARCH == aarch64 ]]; then
                apply_one swiftshader-vulkan swiftshader-vulkan-windows-arm64-jit
            fi
        fi
        cmake -S "$src/swiftshader-vulkan" -B "$work/swiftshader-vulkan" "${cmake_options[@]}" \
            "-DCMAKE_BUILD_TYPE=$build_type" \
            -DCMAKE_CXX_FLAGS="${CXXFLAGS:-} -Wno-deprecated-declarations" \
            -DSWIFTSHADER_BUILD_TESTS=OFF -DSWIFTSHADER_WARNINGS_AS_ERRORS=OFF -DSPIRV_WERROR=OFF
        cmake --build "$work/swiftshader-vulkan" --parallel "$jobs" --target vk_swiftshader
        "${install_library[@]}" "$work/swiftshader-vulkan/$swiftshader_library" "$vulkan/icds/"
        if [[ $EMU_HOST == *-macos ]]; then
            jq --arg library "./libvk_swiftshader.$library_suffix" '.ICD.library_path = $library' \
                "$work/swiftshader-vulkan/$icd_directory/vk_swiftshader_icd.json" > "$vulkan/icds/vk_swiftshader_icd.json"
        else
            install -m 644 "$work/swiftshader-vulkan/$icd_directory/vk_swiftshader_icd.json" "$vulkan/icds/"
        fi
        cp "$vulkan/icds/$swiftshader_library" "$vulkan/icds/vk_swiftshader_icd.json" "$angle/"
        ;;
    graphics-vulkan)
        mkdir -p "$vulkan/layers" "$angle"
        build_prefix loader-headers
        if [[ $EMU_HOST == aarch64-windows ]]; then
            apply_one loader vulkan-loader-windows-arm64-asm-defines
        fi
        build_prefix loader -DVULKAN_HEADERS_INSTALL_DIR="$prefix" -DSYSCONFDIR=/etc
        loader="$prefix/lib/libvulkan.$library_suffix"
        header_options=()
        if [[ $EMU_HOST == *-windows ]]; then
            loader="$prefix/bin/vulkan-1.dll"
            header_options+=(-DVULKAN_HEADERS_ENABLE_MODULE=OFF -DVULKAN_HEADERS_ENABLE_TESTS=OFF)
        fi
        install -m 755 "$loader" "$vulkan/"
        install -m 755 "$loader" "$angle/"

        build_prefix SPIRV-Headers
        build_prefix Vulkan-Headers ${header_options[@]+"${header_options[@]}"}
        apply_one glslang glslang-spvbuilder-cstdint
        ln -s "$src/SPIRV-Tools" "$src/glslang/External/spirv-tools"
        build_prefix glslang -DBUILD_EXTERNAL=ON -DENABLE_OPT=ON -DGLSLANG_TESTS=OFF \
            -DSPIRV-Headers_SOURCE_DIR="$src/SPIRV-Headers" -DSPIRV_SKIP_TESTS=ON
        if [[ $EMU_HOST == *-windows ]]; then
            install -m 755 "$prefix/bin/glslang.exe" "$vulkan/glslangValidator.exe"
        else
            install -m 755 "$prefix/bin/glslangValidator" "$vulkan/"
        fi
        if [[ $EMU_HOST == aarch64-macos ]]; then
            bash scripts/build-macos-vulkan-drivers.sh "$work/macos-vulkan" "$vulkan" "$stage/licenses"
        fi
        build_prefix Vulkan-Utility-Libraries
        if [[ $EMU_HOST != *-windows ]]; then
            build_prefix jsoncpp -DBUILD_SHARED_LIBS=OFF -DJSONCPP_WITH_TESTS=OFF
            apply_one robin-hood-hashing robin-hood-include-cstdint
            build_prefix robin-hood-hashing -DRH_STANDALONE_PROJECT=OFF
            build_prefix valijson -Dvalijson_BUILD_TESTS=OFF
            apply_one VulkanTools vulkan-api-dump-retain-dispatch-key
            build_prefix VulkanTools -DBUILD_APIDUMP=ON -DBUILD_MONITOR=ON -DBUILD_SCREENSHOT=ON \
                -DBUILD_VIA=OFF -DBUILD_LAYERMGR=OFF -DBUILD_WERROR=OFF
        fi
        if [[ $EMU_HOST == *-windows ]]; then
            validation=Vulkan-ValidationLayers
            cmake -S "$src/$validation" -B "$work/$validation" "${cmake_options[@]}" \
                -DBUILD_WERROR=OFF \
                "-DCMAKE_CXX_FLAGS=${CXXFLAGS:-} -Wno-unused-function -Wno-unused-template -Wno-unused-private-field"
            cmake --build "$work/$validation" --parallel "$jobs" --target vvl
            install -m 755 "$work/$validation/layers/VkLayer_khronos_validation.dll" "$vulkan/layers/"
            install -m 644 "$work/$validation/layers/VkLayer_khronos_validation.json" "$vulkan/layers/"
        else
            build_prefix Vulkan-ValidationLayers -DBUILD_WERROR=OFF
            for library in "$prefix"/lib/libVkLayer*."$library_suffix"; do
                install -m 755 "$library" "$vulkan/layers/"
            done
            while IFS= read -r -d '' manifest; do
                install -m 644 "$manifest" "$vulkan/layers/"
            done < <(find "$prefix/share/vulkan" -name VkLayer\*.json -type f -print0)
        fi
        ;;
    graphics-angle)
        apply_one gn gn-native-libc
        apply_one angle angle-bundled-swiftshader-icd
        apply_one angle angle-shader-vars-stdint
        apply_one angle/third_party/abseil-cpp angle-abseil-str-format-stdint
        if [[ $EMU_HOST == *-windows ]]; then
            vma="$src/angle/third_party/vulkan_memory_allocator"
            sed -i 's/\r$//' "$vma/include/vk_mem_alloc.h"
            sed 's/\r$//' "$root/patches/angle-vma-include-cstdio.patch" | patch -t -p1 -d "$vma"
        else
            apply_one angle/third_party/vulkan_memory_allocator angle-vma-include-cstdio
        fi
        if [[ $EMU_HOST == *-macos ]]; then
            apply_one angle/third_party/zlib angle-zlib-macos-fdopen
        fi
        gn_binary=gn
        if [[ $EMU_HOST == *-windows ]]; then
            gn_binary=gn.exe
            apply_one gn gn-windows-escape-string
            apply_one angle/build angle-windows-vs-sdk
            apply_one angle/build angle-windows-debugger-dlls
            apply_one angle/build angle-windows-sdk-resource-compiler
            apply_one angle/build angle-windows-reproducible-dlls
            apply_one angle angle-windows-spirv-type-equality
            export LD=lld-link.exe
        fi
        (
            # GN runs on the build host. ANGLE selects its target CPU below.
            if [[ $EMU_HOST == *-macos ]]; then
                unset CFLAGS CXXFLAGS LDFLAGS
            fi
            if [[ $EMU_HOST == aarch64-windows ]]; then
                sed -i 's@/MACHINE:x64@/MACHINE:ARM64@g' "$src/gn/build/gen.py"
                sed -i '/^    case PROCESSOR_ARCHITECTURE_IA64:/i\    case PROCESSOR_ARCHITECTURE_ARM64:\n      return "aarch64";' "$src/gn/src/util/sys_info.cc"
                sed -i '/^  win_toolchains(host_cpu) {$/,/^  }$/d' "$src/angle/build/toolchain/win/BUILD.gn"
            fi
            "$python" "$src/gn/build/gen.py" --no-last-commit-position --out-path="$work/gn"
        )
        # Pin the version header because the source archive contains no Git metadata.
        cat > "$work/gn/last_commit_position.h" <<'GN_VERSION'
#pragma once
#define LAST_COMMIT_POSITION_NUM 1968
#define LAST_COMMIT_POSITION "1968 (0725d782)"
GN_VERSION
        ninja -C "$work/gn" -j "$jobs" "$gn_binary"
        # ANGLE's DEPS supplies this argument when checked out using gclient.
        printf 'generate_location_tags = false\n' > "$src/angle/build/config/gclient_args.gni"
        mkdir -p "$work/angle"
        clang_root=/usr/lib/llvm-21
        use_lld=false
        gn_arch=x64
        if [[ $EMU_ARCH == aarch64 ]]; then
            gn_arch=arm64
        fi
        if [[ $EMU_HOST == *-macos ]]; then
            # Chromium's Darwin linker helper invokes python through env.
            mkdir -p "$work/bin"
            ln -s "$(command -v "$python")" "$work/bin/python"
            export PATH="$work/bin:$PATH"
            clang_root=$(dirname "$(dirname "$(xcrun --find clang)")")
        elif [[ $EMU_HOST == *-windows ]]; then
            clang_root=$(cygpath -m "$(dirname "$(dirname "$(command -v "$CXX")")")")
            use_lld=true
            export DEPOT_TOOLS_WIN_TOOLCHAIN=0
            export GYP_MSVS_OVERRIDE_PATH
            GYP_MSVS_OVERRIDE_PATH=$(cygpath -m "$VSINSTALLDIR")
            export vs2026_install="$GYP_MSVS_OVERRIDE_PATH"
        elif [[ $EMU_HOST == *-musl ]]; then
            clang_root=/usr/lib/llvm21
            if [[ $EMU_ARCH == aarch64 ]]; then
                clang_target=$("$CC" -dumpmachine)
                sed -i "s/--target=aarch64-linux-gnu/--target=$clang_target/g" \
                    "$src/angle/build/config/compiler/BUILD.gn"
            fi
        fi
        cat > "$work/angle/args.gn" <<ARGS
target_cpu = "$gn_arch"
is_debug = false
is_component_build = false
use_custom_libcxx = false
use_sysroot = false
clang_use_chrome_plugins = false
clang_base_path = "$clang_root"
angle_enable_swiftshader = false
angle_standalone = false
angle_build_all = false
angle_use_custom_libvulkan = false
angle_build_vulkan_system_info = false
treat_warnings_as_errors = false
use_lld = $use_lld
use_gold = false
ARGS
        if [[ $EMU_HOST == *-macos ]]; then
            cat >> "$work/angle/args.gn" <<ARGS
target_os = "mac"
symbol_level = 0
mac_deployment_target = "12.0"
mac_sdk_path = "$(xcrun --sdk macosx --show-sdk-path)"
use_system_xcode = true
angle_enable_metal = true
ARGS
        elif [[ $EMU_HOST == *-windows ]]; then
            angle_revision=$("$python" -c 'import json; from pathlib import Path; url = json.loads(Path("locks/graphics.json").read_text())["angle"]["url"]; print(url.rsplit("/", 1)[-1].removesuffix(".tar.gz"))')
            printf 'LASTCHANGE=%s\nLASTCHANGE_YEAR=%s\n' "$angle_revision" \
                "$(date -u -d "@${SOURCE_DATE_EPOCH:?}" +%Y)" > "$src/angle/build/util/LASTCHANGE"
            printf '%s\n' "${SOURCE_DATE_EPOCH:?}" > "$src/angle/build/util/LASTCHANGE.committime"
            cat >> "$work/angle/args.gn" <<ARGS
target_os = "win"
symbol_level = 0
ARGS
        fi
        "$work/gn/$gn_binary" gen "$work/angle" --root="$src/angle" --script-executable="$(command -v "$python")"
        libraries=(libEGL."$library_suffix" libGLESv2."$library_suffix" libshadertranslator."$library_suffix")
        if [[ $EMU_HOST == *-windows ]]; then
            libraries[2]=shadertranslator.dll
        fi
        ninja -C "$work/angle" -j "$jobs" "${libraries[@]}"
        mkdir -p "$angle"
        for library in "${libraries[@]}"; do
            "${install_library[@]}" "$work/angle/$library" "$angle/"
        done
        if [[ $EMU_HOST == *-windows ]]; then
            mv "$angle/shadertranslator.dll" "$angle/libshadertranslator.dll"
        fi
        ;;
    graphics-mesa)
        mkdir -p "$work/bin"
        ln -s /usr/bin/llvm-config-21 "$work/bin/llvm-config"
        export PATH="$work/bin:$PATH"
        # Pass the selected interpreter to Mesa's generators.
        printf "[binaries]\npython3 = '''%s'''\n" "$mesa_python" > "$work/mesa-native.ini"
        # Mesa embeds the prefix in the runtime driver and data search paths.
        mesa_install="$work/mesa-install/usr/local"
        shared_llvm=enabled
        if [[ $EMU_HOST == *-musl ]]; then
            # Qt can load a system Mesa built with a different LLVM version.
            shared_llvm=disabled
            apply_one mesa mesa-lavapipe-icd-symbols
        fi
        meson setup "$work/mesa" "$src/mesa" --buildtype=release --wrap-mode=nodownload \
            --native-file "$work/mesa-native.ini" \
            --prefix=/usr/local --libdir=lib \
            -Dplatforms=x11 -Dgallium-drivers=llvmpipe -Dvulkan-drivers=swrast \
            -Dllvm=enabled "-Dshared-llvm=$shared_llvm" -Dglvnd=disabled -Degl=enabled \
            -Dgles1=enabled -Dgles2=enabled -Dopengl=true -Dgbm=enabled -Dglx=dri \
            -Dvideo-codecs=[]
        meson compile -C "$work/mesa" -j "$jobs"
        meson install -C "$work/mesa" --destdir "$work/mesa-install" --strip
        mesa_lib="$mesa_install/lib"
        llvmpipe="$common/gles_llvmpipe"
        mkdir -p "$llvmpipe/dri" "$llvmpipe/gbm" "$vulkan/icds"
        install -m 755 "$mesa_lib"/lib{EGL,GLESv2,gbm,GL}.so "$mesa_lib"/libgallium-*.so "$llvmpipe/"
        install -m 755 "$mesa_lib/libGLESv1_CM.so" "$llvmpipe/libGLES_CM.so"
        install -m 755 "$mesa_lib"/dri/{kms_swrast_dri,swrast_dri,libdril_dri}.so "$llvmpipe/dri/"
        install -m 755 "$mesa_lib/gbm/dri_gbm.so" "$llvmpipe/gbm/"
        install -m 755 "$mesa_lib/libvulkan_lvp.so" "$vulkan/icds/"
        install -m 644 "$mesa_install/share/vulkan/icd.d/lvp_icd.$EMU_ARCH.json" "$vulkan/icds/lvp_icd.json"
        sed -i 's|"library_path"[[:space:]]*:[[:space:]]*"[^"]*"|"library_path": "./libvulkan_lvp.so"|' \
            "$vulkan/icds/lvp_icd.json"
        install -D -m 644 "$src/mesa/docs/license.rst" "$stage/licenses/mesa/license.rst"
        cp -a "$src/mesa/licenses" "$stage/licenses/mesa/"
        ;;
esac

mkdir -p "$stage/licenses"
for package in "$src"/*; do
    directory="$stage/licenses/${package##*/}"
    for notice in "$package"/{LICENSE*,COPYING*,NOTICE*}; do
        if [[ -f "$notice" ]]; then
            mkdir -p "$directory"
            cp -L -- "$notice" "$directory/"
        fi
    done
done
bash scripts/archive-component.sh "$work/stage" "$work/$component.tar.zst" graphics
mv -f "$work/$component.tar.zst" "$EMU_COMPONENTS/$component.tar.zst"
