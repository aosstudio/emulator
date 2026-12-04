# Build the Linux x86_64 emulator

Use a disk-backed Debian 13 x86-64 workspace and initialize `build-common` with `git submodule update --init`. The build writes downloads, intermediates and the SDK Manager archive under `out/`. The package contains GUI and headless emulator executables. The verification lock pins the AOSStudio SDK, JDK and guest kernel Nightlies by SHA-256.

Each component can run in a separate checkout. Install only the host dependencies required for its target, then run the matching Make target.

```bash
sudo bash ci/host-deps.sh qt
make qt JOBS="$(nproc)"
```

Repeat for `netsim` and `firmware`. The graphics targets are `graphics-angle`, `graphics-swiftshader-gles`, `graphics-swiftshader-vulkan`, `graphics-vulkan`, and `graphics-mesa`. The Mesa host-dependency setup installs the Python generators for Debian's system Python.

```bash
sudo bash ci/host-deps.sh graphics-mesa
make graphics-mesa JOBS="$(nproc)"
```

The graphics targets can run in separate checkouts. To build all five in one checkout, install their host dependencies with `sudo bash ci/host-deps.sh graphics` and run `make graphics`. Bring the eight `out/components/*.tar.zst` archives into one checkout for assembly. Component archives and the SDK ZIP use the pinned QEMU commit time and canonical file modes.

```bash
sudo bash ci/host-deps.sh package
make package JOBS="$(nproc)"
```

The emulator ZIP is `out/dist/aosstudio-emulator-37.3.10-x86_64-linux-gnu.zip`. Verification installs it through an isolated SDK Manager repository, checks the host ELF baseline, and boots the guest kernel with the packaged headless executable.

```bash
sudo bash ci/host-deps.sh verify
make verify
```
