if(PROJECT_NAME STREQUAL "Android-Emulator")
  # This source revision disables TCMalloc when gfxstream is enabled.
  set(TCMALLOC_FOUND TRUE)

  if(AOS_MUSL)
    set(AOS_UUID_NOTICE "${CMAKE_CURRENT_SOURCE_DIR}/LICENSES/LICENSE.UUID")
    set(AOS_XML2_NOTICE "${CMAKE_CURRENT_SOURCE_DIR}/LICENSES/LICENSE.LIBXML2")
    set(AOS_LIBUNWIND_NOTICE "${CMAKE_CURRENT_SOURCE_DIR}/LICENSES/LICENSE.LIBUNWIND")
    add_compile_definitions(AEMU_HAS_STRLCPY=1)
    find_library(AOS_INTL NAMES libintl.so.8 REQUIRED)
    cmake_language(DEFER CALL target_link_libraries glib2_${ANDROID_TARGET_TAG} PRIVATE "${AOS_INTL}")
    # The checked-in host configuration selects QEMU's ucontext backend.
    find_library(AOS_UCONTEXT_POSIX NAMES libucontext_posix.so.1 REQUIRED)
    find_library(AOS_UCONTEXT_CORE NAMES libucontext.so.1 REQUIRED)
    cmake_language(DEFER CALL target_link_libraries android-qemu-deps INTERFACE
                   "${AOS_UCONTEXT_POSIX}" "${AOS_UCONTEXT_CORE}")
  else()
    set(AOS_UUID_NOTICE "/usr/share/doc/libuuid1/copyright")
    set(AOS_XML2_NOTICE "/usr/share/doc/libxml2/copyright")
    set(AOS_LIBUNWIND_NOTICE "/usr/share/doc/libunwind8/copyright")
  endif()

  # Match the Linux toolchain's SDK package layout with the native compiler.
  set(RUNTIME_OS_PROPERTIES
      "LINK_FLAGS>=-Wl,-rpath,'$ORIGIN/lib64:$ORIGIN' -Wl,--disable-new-dtags")

  # Clang retains absolute paths in nested gRPC template type names in DWARF.
  cmake_language(DEFER CALL target_compile_options grpc PRIVATE -g0)

  # Keep GUI QEMU's discarded DWARF out of the release build IDs.
  if(AOS_EMULATOR_ARCH STREQUAL "x86_64")
    cmake_language(DEFER CALL target_link_options qemu-system-x86_64 PRIVATE LINKER:--strip-debug)
  elseif(AOS_EMULATOR_ARCH STREQUAL "aarch64")
    # Match the conversions accepted by the existing x86-64 compilation.
    cmake_language(DEFER CALL set_property SOURCE
      "${CMAKE_CURRENT_SOURCE_DIR}/android/android-emu/android/camera/camera-service.cpp"
      "${CMAKE_CURRENT_SOURCE_DIR}/android/android-emu/android/emulation/address_space_graphics.cpp"
      TARGET_DIRECTORY android-emu APPEND PROPERTY COMPILE_OPTIONS -Wno-c++11-narrowing)
    # These Qt event handlers include gfxstream's legacy XKB header.
    cmake_language(DEFER CALL set_property SOURCE
      "${CMAKE_CURRENT_SOURCE_DIR}/android/android-ui/modules/aemu-ui-qt/src/android/skin/qt/native-event-filter-factory.cpp"
      "${CMAKE_CURRENT_SOURCE_DIR}/android/android-ui/modules/aemu-ui-qt/src/android/skin/qt/native-keyboard-event-handler.cpp"
      TARGET_DIRECTORY aemu-ui-qt APPEND PROPERTY COMPILE_OPTIONS -Wno-register)
  endif()
  cmake_language(DEFER CALL target_link_options qemu-system-aarch64 PRIVATE LINKER:--strip-debug)

  include(CMakePushCheckState)
  include(CheckSymbolExists)
  cmake_push_check_state(RESET)
  set(CMAKE_REQUIRED_DEFINITIONS -D_GNU_SOURCE)
  check_symbol_exists(memfd_create "sys/mman.h" HAVE_MEMFD_CREATE)
  cmake_pop_check_state()
  if(HAVE_MEMFD_CREATE)
    set_property(SOURCE util/memfd.c APPEND PROPERTY COMPILE_DEFINITIONS CONFIG_MEMFD)
  endif()

  include(CheckIncludeFile)
  check_include_file(stropts.h HAVE_STROPTS_H)
  if(NOT HAVE_STROPTS_H)
    # Keep the emulator's curl feature configuration and use the host's header availability.
    set(curl_config "${CMAKE_CURRENT_SOURCE_DIR}/android/third_party/libcurl/linux-${AOS_EMULATOR_ARCH}/curl_config.h")
    file(CONFIGURE OUTPUT "${CMAKE_BINARY_DIR}/host-curl/curl_config.h"
         CONTENT "#include \"@curl_config@\"\n#undef HAVE_STROPTS_H\n" @ONLY)
    cmake_language(DEFER CALL target_include_directories curl BEFORE PRIVATE "${CMAKE_BINARY_DIR}/host-curl")
  endif()
endif()
