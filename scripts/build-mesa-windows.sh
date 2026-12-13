#!/usr/bin/env bash
set -euo pipefail

work="${EMU_WORK:?Set EMU_WORK to the build directory}"
python=${PYTHON:-python3}
jobs=${JOBS:-8}
src="$work/source"
mesa="$src/mesa"
stage="$work/stage/graphics"
runtime="$work/install"
builder="$work/tools"
wheels="$work/python"
icds="$stage/common/vulkan/$EMU_HOST_TAG/icds"
compiler=$(dirname "$(command -v "$CC")")
case "$EMU_ARCH" in
    aarch64) msys_prefix=clangarm64 ;;
    x86_64) msys_prefix=clang64 ;;
esac
tools="$builder/$msys_prefix"
mkdir -p "$builder" "$wheels" "$icds" "$stage/licenses/mesa"

"$python" scripts/inputs.py graphics-mesa "$src"
"$python" scripts/inputs.py "mesa-windows-$EMU_ARCH" "$work"
for package in "$work/mesa-host/"mingw-*.pkg.tar.zst; do
    "$EMU_TAR" --zstd -xf "$package" -C "$builder" "$msys_prefix"
done
for package in "$work/mesa-host/"{flex,bison,m4}-*.pkg.tar.zst; do
    "$EMU_TAR" --zstd -xf "$package" -C "$builder" usr
done
for wheel in "$work/mesa-host/"*.whl; do
    "$python" -m zipfile -e "$(cygpath -m "$wheel")" "$(cygpath -m "$wheels")"
done
shader="graphics/common/vulkan/$EMU_HOST_TAG/glslangValidator.exe"
"$EMU_TAR" --zstd -xf "$EMU_COMPONENTS/graphics-vulkan.tar.zst" -C "$builder" "$shader"
shader_dir=$(dirname "$builder/$shader")
export PATH="$shader_dir:$builder/usr/bin:$tools/bin:$PATH"
export BISON_PKGDATADIR M4 TEMP TMP PYTHONPATH PKG_CONFIG_LIBDIR
BISON_PKGDATADIR=$(cygpath -m "$builder/usr/share/bison")
M4=$(cygpath -m "$builder/usr/bin/m4.exe")
TEMP=$(cygpath -w "$TMPDIR")
TMP=$TEMP
PYTHONPATH=$(cygpath -m "$wheels")
PKG_CONFIG_LIBDIR=$(cygpath -m "$tools/lib/pkgconfig")
export LDFLAGS="${LDFLAGS:+$LDFLAGS }-Wl,-s"

cat > "$work/windows.ini" <<MESON
[binaries]
c = '$(cygpath -m "$compiler/$EMU_ARCH-w64-mingw32-clang.exe")'
cpp = '$(cygpath -m "$compiler/$EMU_ARCH-w64-mingw32-clang++.exe")'
ar = '$(cygpath -m "$compiler/llvm-ar.exe")'
strip = '$(cygpath -m "$compiler/llvm-strip.exe")'
llvm-config = '$(cygpath -m "$tools/bin/llvm-config.exe")'
pkg-config = '$(cygpath -m "$tools/bin/pkgconf.exe")'
python3 = '$(cygpath -m "$(command -v "$python")")'
MESON
"$python" -m mesonbuild.mesonmain setup "$work/mesa" "$mesa" \
    --buildtype=minsize --wrap-mode=nodownload --native-file "$work/windows.ini" \
    --prefix "$(cygpath -m "$runtime")" \
    -Dplatforms=windows -Dgallium-drivers=llvmpipe -Dvulkan-drivers=swrast \
    -Dllvm=enabled -Dshared-llvm=enabled -Dopengl=false -Dglx=disabled \
    -Degl=disabled -Dgles1=disabled -Dgles2=disabled -Dgbm=disabled -Dvideo-codecs=[]
"$python" -m mesonbuild.mesonmain compile -C "$work/mesa" -j "$jobs"
"$python" -m mesonbuild.mesonmain install -C "$work/mesa" --strip

install -m755 "$runtime/bin/vulkan_lvp.dll" "$icds/libvulkan_lvp.dll"
install -m644 "$runtime/share/vulkan/icd.d/lvp_icd.$EMU_ARCH.json" "$icds/lvp_icd.json"
sed -i 's|"library_path"[[:space:]]*:[[:space:]]*"[^"]*"|"library_path": "./libvulkan_lvp.dll"|' "$icds/lvp_icd.json"
for dll in libLLVM-23.dll libffi-8.dll libxml2-16.dll libzstd.dll libiconv-2.dll libz-1.dll zlib1.dll; do
    install -m755 "$tools/bin/$dll" "$icds/"
done
install -m755 "$compiler"/lib{c++,unwind}.dll "$icds/"
cp -a "$mesa/licenses" "$stage/licenses/mesa/"
install -m644 "$mesa/docs/license.rst" "$stage/licenses/mesa/"
install -D -m644 "$mesa/subprojects/DirectX-Headers-1.0/LICENSE" "$stage/licenses/mesa-directx-headers/LICENSE"
for name in llvm-libs libffi libxml2 zstd libiconv zlib; do
    cp -a "$tools/share/licenses/$name" "$stage/licenses/mesa-$name"
done
install -D -m644 "$compiler/../LICENSE.TXT" "$stage/licenses/mesa-llvm-mingw/LICENSE.TXT"
bash scripts/archive-component.sh "$work/stage" "$work/graphics-mesa.tar.zst" graphics
mv -f "$work/graphics-mesa.tar.zst" "$EMU_COMPONENTS/"
