if(PROJECT_NAME STREQUAL "Android-Emulator")
  include("${CMAKE_CURRENT_SOURCE_DIR}/android/build/cmake/toolchain.cmake")
  toolchain_configure_tags("$ENV{EMU_HOST_TAG}")

  # The Intel compiler output can run under Rosetta for build-time generators.
  set(CROSSCOMPILE FALSE)
  set(CMAKE_SYSTEM_PROCESSOR "$ENV{EMU_MAC_ARCH}")
  set(ANDROID_HOST_TAG "${ANDROID_TARGET_TAG}")
  add_compile_definitions(_DARWIN_C_SOURCE=1)
  set(ANDROID_ASM_TYPE macho64)
  set(ANDROID_SYSROOT "${CMAKE_OSX_SYSROOT}")
  set(CMAKE_INSTALL_NAME_DIR "@rpath")
  # Executables are installed at the package root and under qemu/<host>.
  set(CMAKE_INSTALL_RPATH
      "@loader_path"
      "@loader_path/lib64"
      "@loader_path/lib64/qt/lib"
      "@loader_path/../../lib64"
      "@loader_path/../../lib64/qt/lib")
  # Keep the UUID independent of the build directory for every linked library.
  set(CMAKE_BUILD_WITH_INSTALL_RPATH ON)
  set(RUNTIME_OS_PROPERTIES "BUILD_WITH_INSTALL_RPATH=ON")
endif()
