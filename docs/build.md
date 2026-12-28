# Build the emulator

Use a disk-backed workspace. Initialize `build-common` and `sdk` with `git submodule update --init`. The build writes downloads, intermediates and the SDK Manager archive under `out/`. The package contains GUI and headless emulator executables. Verification uses the SDK installer from the submodule and a local repository containing only the Emulator ZIP. The verification lock pins the Command-Line Tools and JDK releases for each host and the guest kernels used by Linux boot tests.

## Versioned releases

Run **Release** on `main` with a positive `build_revision` starting at `1`. It checks the Nightly ZIP for every host in the Build matrix against the version in `locks/sources.json` and publishes all eight unchanged under `v<version>-<build_revision>`. Use a new revision for changed contents.

## Windows

Use native Python 3.13 and LLVM-MinGW from `locks/windows-toolchains.tsv`, CMake, Ninja, and Visual Studio 2026 with the matching C++ and ATL libraries and Windows SDK 26100. Initialize the Visual Studio developer environment for x64 or ARM64 before opening the shell. The build uses Clang with the Microsoft SDK and runtime. Install Make, patch, util-linux, NASM, jq, GNU tar, and Zstandard in MSYS2, and put the native LLVM tools on the shell path.

Create `clang-cl.exe` and `lld-link.exe` hard links to `clang-23.exe` and `ld.lld.exe` in the toolchain's `bin` directory if the ZIP omits them. In that directory, set `--target=<arch>-pc-windows-msvc` in `<arch>-w64-windows-gnu-clang-cl.cfg`, using `x86_64` or `aarch64` for `<arch>`.

Reuse the Debian x86-64 firmware archive at `out/components/firmware.tar.zst`. From an MSYS2 shell in the checkout, run:

```bash
make build PYTHON=python JOBS="$(nproc)"
make verify PYTHON=python
```

The Windows verifier installs the ZIP using SDK Manager, checks native PE architecture and backend startup, and checks a disk image with `qemu-img`. Run a cold-boot AVD on a machine with WHPX enabled to verify hardware acceleration.

## Linux

Use the native architecture of the target host. The build matrix uses Debian 13 for glibc and Alpine 3.24 for musl, on both x86-64 and AArch64.

Each component can run in a separate checkout. Install only the host dependencies required for its target, then run the matching Make target.

```bash
sudo bash ci/host-deps.sh qt
make qt JOBS="$(nproc)"
```

Repeat for `netsim`. Build `firmware` once on Debian x86-64 and reuse its archive on all hosts. The graphics targets are `graphics-angle`, `graphics-swiftshader-gles`, `graphics-swiftshader-vulkan`, `graphics-vulkan`, and `graphics-mesa`. The host dependency setup installs the Mesa generators for the system Python.

```bash
sudo bash ci/host-deps.sh graphics-mesa
make graphics-mesa JOBS="$(nproc)"
```

The graphics targets can run in separate checkouts. To build all five in one checkout, install their host dependencies with `sudo bash ci/host-deps.sh graphics` and run `make graphics`. For assembly, collect the seven native archives under `out/components/<host>/` and the common firmware at `out/components/firmware.tar.zst`. Component archives and the SDK ZIP use the pinned QEMU commit time and canonical file modes.

```bash
sudo bash ci/host-deps.sh package
make package JOBS="$(nproc)"
```

The emulator ZIP is `out/dist/aosstudio-emulator-37.3.10-<host>.zip`. Run `make package-name` to print its filename. The ZIP includes the component license notices. The release's source revision records the build input locks. The package includes the default 3D camera scene and four fallback media files. The fallback videos are stored as H.264 MP4 inputs so each host packages the same bytes. Asset credits are included under `emulator/licenses/virtualscene/`. Verification installs the ZIP through an isolated SDK Manager repository, checks the architecture and libc of the payload, and boots the matching guest kernel with the packaged headless executable.

The package step follows ELF imports recursively and gives each consumer a relative search path. The Linux ZIP carries its private libraries under `lib64/runtime` and their notices under `licenses/linux-runtime`. Verification checks that every dependency outside the host libc, loader and GNU host systemd libraries resolves inside the extracted package, even when the build machine has the same library installed.

The [build-common submodule](../build-common) supplies the Linux package and notice tables. Packaging selects the rows marked `emulator`.

```bash
sudo bash ci/host-deps.sh verify
make verify
```

## macOS

Use Xcode 27.2 with the Metal Toolchain, Python 3.13, and the build tools installed by `ci/host-deps.sh`. Select Xcode for the shell with `DEVELOPER_DIR`. The deployment target is macOS 12. An Apple Silicon host can cross-compile the Intel build with Rosetta available to run x86-64 build tools.

The macOS components are `qt`, `netsim`, `graphics-angle`, `graphics-swiftshader-gles`, `graphics-swiftshader-vulkan`, and `graphics-vulkan`. Use the same Debian x86-64 firmware archive at `out/components/firmware.tar.zst`. Select `aarch64-macos` or `x86_64-macos` as the build host.

```bash
export DEVELOPER_DIR=/Applications/Xcode_27.2.app/Contents/Developer
export EMU_HOST=aarch64-macos
export PYTHON=python3.13
bash ci/host-deps.sh qt
gmake build JOBS="$(sysctl -n hw.logicalcpu)"
gmake verify
```

Run `verify` with a Python interpreter for the package architecture. It checks SDK Manager installation, Mach-O architectures and deployment targets, emulator startup and AVD listing, and creation and integrity checking of a disk image with `qemu-img`. On Apple Silicon, automatic Vulkan selection uses Lavapipe in headless mode or on standard AVDs without Metal 4. Vulkan in host mode uses KosmicKrisp on macOS 26 with Metal 4 and falls back to MoltenVK on other supported systems. The rest of the package supports macOS 12. The Intel package uses the upstream SwiftShader Vulkan fallback.

### Reproducing CI builds

macOS CI gets CMake from Homebrew. The version can vary between jobs or reruns as runner images and Homebrew formulae change, even with the same Xcode version and source revisions. CMake version differences can affect artifact hashes. For example, CMake 4.4.5 and 4.5.1 generated different policy ranges in Qt's `Qt6Targets.cmake`.

For a byte-for-byte comparison, find the CMake version in the dependency setup log of the job that built the artifact and match it locally. Use `cmake --version` to check your local version. For a cache hit, check the original build job's log. Rebuild in a fresh work directory after changing CMake versions.

## Build cache

Builds on a branch store the shared firmware, host component archives, and Emulator ZIPs in that branch's draft release. A later build reuses an archive when its build inputs match. Each restored archive is checked against the release asset's SHA-256, and restored Emulator ZIPs still run the normal verification job. Builds on `main` publish the verified ZIPs for the selected ABIs to Nightly.
