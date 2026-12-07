# Build the Linux emulator

Use a disk-backed workspace with the native architecture of the target host. The build matrix uses Debian 13 for glibc and Alpine 3.24 for musl, on both x86-64 and AArch64. Initialize `build-common` with `git submodule update --init`. The build writes downloads, intermediates and the SDK Manager archive under `out/`. The package contains GUI and headless emulator executables. The verification lock pins the matching SDK and JDK Nightlies and the guest kernel for each architecture by SHA-256.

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

The emulator ZIP is `out/dist/aosstudio-emulator-37.3.10-<host>.zip`. Run `make package-name` to print its filename. The ZIP includes the component license notices. The release's source revision records the build input locks. Verification installs the ZIP through an isolated SDK Manager repository, checks the architecture and libc of the payload, and boots the matching guest kernel with the packaged headless executable. The musl builds load X11 and XCB libraries from the host's package manager.

```bash
sudo bash ci/host-deps.sh verify
make verify
```

Builds on a branch store the shared firmware, host component archives, and Emulator ZIPs in that branch's draft release. A later build reuses an archive when its build inputs match. Each restored archive is checked against the release asset's SHA-256, and restored Emulator ZIPs still run the normal verification job. Builds on `main` publish the verified ZIPs for the selected ABIs to Nightly.
