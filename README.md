# AOSStudio Emulator

AOSStudio Emulator builds the host emulator from pinned public sources. The package provides the graphical and headless backends, host utilities, rendering libraries and firmware used to run virtual devices.

## Host targets

- `x86_64-linux-gnu`
- `x86_64-linux-musl`
- `aarch64-linux-gnu`
- `aarch64-linux-musl`
- `aarch64-macos`
- `x86_64-macos`
- `x86_64-windows`
- `aarch64-windows`

The macOS packages support macOS 12 or later. [Build guide](docs/build.md)

On Linux, the emulator opens a native Wayland window in a Wayland session and uses X11/XCB in an X11 session. Set `QT_QPA_PLATFORM=xcb` to use XWayland on a Wayland desktop. Native Wayland requires the host Wayland client, cursor, and EGL libraries.

On Windows, enable Windows Hypervisor Platform. Use Windows 10 version 2004 or later on x86-64. On ARM64, use Windows 11 24H2 with the April 2025 optional update or a later cumulative update. ARM64 AVDs cold boot because the WHPX virtual interrupt controller cannot save snapshots. [WHPX requirements](https://www.qemu.org/docs/master/system/whpx.html)

[LICENSE](LICENSE) covers the code in this repository. Packaged components retain their respective licenses and notices.
