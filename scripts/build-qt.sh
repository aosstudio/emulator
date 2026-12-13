#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
work="${EMU_WORK:?Set EMU_WORK to the build directory}"
sources="$work/source/qt"
install="$work/stage/qt"
overlay=${EMU_HOST_OVERLAY:-}
host_lib=$EMU_HOST_LIB
jobs=${JOBS:-$(nproc)}
"${PYTHON:-python3}" scripts/inputs.py qt "$sources"
if [[ $EMU_HOST == *-macos ]]; then
    for change in qt-libpng-macos-fp-header qt-macos-no-agl; do
        patch -t -p1 -d "$sources/qtbase" < "patches/$change.patch"
    done
elif [[ $EMU_HOST == *-windows ]]; then
    patch --batch --forward --fuzz=0 -p1 -d "$sources/qtbase" \
        < patches/qt-windows-standard-iterators.patch
fi
common=(
    -GNinja -DCMAKE_BUILD_TYPE=Release
    "-DCMAKE_C_COMPILER=$CC" "-DCMAKE_CXX_COMPILER=$CXX"
    -DCMAKE_BUILD_RPATH_USE_ORIGIN=ON
    -DQT_BUILD_TESTS=OFF -DQT_BUILD_EXAMPLES=OFF
    -DCMAKE_FIND_PACKAGE_TARGETS_GLOBAL=ON
)
base_options=(-DFEATURE_xcb=ON)
platform_plugin=libqxcbAndroidEmu.so
install_prefix=$install
destdir=
if [[ $EMU_HOST == *-macos ]]; then
    # Stage a fixed install prefix so it can be recorded in Qt's build metadata.
    install_prefix=/qt
    destdir=$work/stage
    export LDFLAGS="${LDFLAGS:+$LDFLAGS }-Wl,-reproducible,-S"
    common+=("-DCMAKE_OSX_ARCHITECTURES=$EMU_MAC_ARCH" -DCMAKE_OSX_DEPLOYMENT_TARGET=12.0)
    # Use the installed relative RPATH at link time so it also determines the UUID.
    base_options=(-DFEATURE_xcb=OFF -DFEATURE_framework=OFF -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON)
    platform_plugin=libqcocoaAndroidEmu.dylib
elif [[ $EMU_HOST == *-windows ]]; then
    common+=(
        -DCMAKE_BUILD_TYPE=MinSizeRel
        "-DCMAKE_C_COMPILER_TARGET=$EMU_ARCH-pc-windows-msvc"
        "-DCMAKE_CXX_COMPILER_TARGET=$EMU_ARCH-pc-windows-msvc"
    )
    # Use the Windows SDK's Schannel backend on every build host.
    base_options=(-DFEATURE_xcb=OFF -DINPUT_openssl=no)
    platform_plugin=qwindowsAndroidEmu.dll
else
    # Qt prefers static Zstd. Keep its symbols private to Qt so the Mesa
    # drivers resolve their own Zstd symbols when they share the process.
    export LDFLAGS="${LDFLAGS:+$LDFLAGS }-Wl,--exclude-libs,libzstd.a"
fi
common+=("-DCMAKE_INSTALL_PREFIX=$install_prefix")
prefix=$install
if [[ -n "$overlay" ]]; then
    prefix="$install;$overlay/usr"
    export LD_LIBRARY_PATH="$overlay$host_lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
fi
# Keep Qt's event dispatch independent of the GUI process's QEMU GLib loop.
cmake -S "$sources/qtbase" -B "$work/qtbase" "${common[@]}" \
    -DCMAKE_PREFIX_PATH="$prefix" -DQT_LIBINFIX=AndroidEmu \
    "${base_options[@]}" -DFEATURE_glib=OFF
cmake --build "$work/qtbase" --parallel "$jobs"
DESTDIR="$destdir" cmake --install "$work/qtbase" --strip
modules=(qtsvg qtimageformats)
if [[ $EMU_HOST == *-windows ]]; then
    export PATH="$install/bin:$PATH"
elif [[ $EMU_HOST == *-linux-* ]]; then
    modules+=(qtwayland)
    for change in patches/qtwayland-*.patch; do
        patch --batch --forward --fuzz=0 -p1 -d "$sources/qtwayland" < "$change"
    done
    # qtwaylandscanner links the freshly staged QtCore before installation.
    export LD_LIBRARY_PATH="$install/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
fi
for module in "${modules[@]}"; do
    options=()
    if [[ $module == qtwayland ]]; then
        options+=(-DFEATURE_wayland_client=ON -DFEATURE_wayland_server=OFF -DFEATURE_wayland_egl=ON)
    fi
    if [[ "$module" = qtimageformats && $EMU_HOST == *-linux-* ]]; then
        options+=(-DINPUT_tiff=system -DINPUT_webp=system)
        if [[ -n "$overlay" ]]; then
            options+=(-DCMAKE_DISABLE_FIND_PACKAGE_WebP=ON)
        fi
    fi
    # Use the installed relative RPATH when linking to the staged QtBase.
    cmake -S "$sources/$module" -B "$work/$module" "${common[@]}" \
        -DCMAKE_PREFIX_PATH="$prefix" -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON ${options[@]+"${options[@]}"}
    cmake --build "$work/$module" --parallel "$jobs"
    DESTDIR="$destdir" cmake --install "$work/$module" --strip
done
if [[ $EMU_HOST == *-macos ]]; then
    sed -i '' "s|^prefix=/qt\$|prefix=\${pcfiledir}/../..|" "$install"/lib/pkgconfig/*.pc
    # These installed files describe QtBase sources that live outside the archive.
    sed -i '' "s|$sources/qtbase|/usr/src/aosstudio-emulator/source/qt/qtbase|g" \
        "$install/lib/cmake/Qt6BuildInternals/QtBuildInternalsExtra.cmake" \
        "$install"/mkspecs/modules/qt_ext_*.pri
    sed -i '' 's|^original_cmake_path=.*|original_cmake_path=cmake|' \
        "$install/bin/qt-cmake" "$install/libexec/qt-cmake-private"
fi
for tool in moc uic rcc; do
    if [[ $EMU_HOST == *-windows && -f "$install/bin/$tool.exe" ]]; then
        "$install/bin/$tool.exe" --version
    else
        "$install/libexec/$tool" --version
    fi
done
test -f "$install/include/QtGui/6.5.3/QtGui/private/qkeymapper_p.h"
test -f "$install/plugins/platforms/$platform_plugin"
mkdir -p "$install/licenses"
for module in qtbase "${modules[@]}"; do
    cp -a "$sources/$module/LICENSES" "$install/licenses/$module"
done
if [[ $EMU_HOST == *-linux-* ]]; then
    sed -n '/<copyright>/,/<\/copyright>/{ /copyright>/d; s/^    //; p; }' \
        "$sources/qtwayland/src/3rdparty/protocol/cursor-shape-v1.xml" \
        > "$install/licenses/qtwayland/cursor-shape-v1.txt"
fi
if [[ $EMU_HOST == *-gnu ]]; then
    while IFS=$'\t' read -r lib package; do
        lib_dir=$host_lib
        doc_dir=/usr/share/doc
        if [[ -n "$overlay" && -e "$overlay$host_lib/$lib" ]]; then
            lib_dir=$overlay$host_lib
            doc_dir=$overlay/usr/share/doc
        fi
        install -m 644 "$lib_dir/$lib" "$install/lib/$lib"
        install -m 644 "$doc_dir/$package/copyright" "$install/licenses/$package.txt"
    done < locks/qt-runtime.tsv
fi
bash scripts/archive-component.sh "$work/stage" "$work/qt.tar.zst" qt
mv -f "$work/qt.tar.zst" "$EMU_COMPONENTS/qt.tar.zst"
