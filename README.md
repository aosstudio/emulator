# AOSStudio Emulator

AOSStudio Emulator builds the host emulator from pinned public sources. The package provides the graphical and headless backends, host utilities, rendering libraries and firmware used to run virtual devices.

## Host targets

- `x86_64-linux-gnu`
- `x86_64-linux-musl`
- `aarch64-linux-gnu`
- `aarch64-linux-musl`
- `aarch64-macos`
- `x86_64-macos`

The macOS packages support macOS 12 or later. [Build guide](docs/build.md)

On Linux, the emulator opens a native Wayland window in a Wayland session and uses X11/XCB in an X11 session. Set `QT_QPA_PLATFORM=xcb` to use XWayland on a Wayland desktop. Native Wayland requires the host Wayland client, cursor, and EGL libraries.

[LICENSE](LICENSE) covers the code in this repository. Packaged components retain their respective licenses and notices.
