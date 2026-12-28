# AOSStudio Emulator

AOSStudio Emulator is a standalone desktop emulator built from pinned public sources. It runs existing Android Studio virtual devices and AOSStudio LineageOS images.

## Host targets

- `x86_64-linux-gnu` (glibc 2.38 or later)
- `x86_64-linux-musl`
- `aarch64-linux-gnu` (glibc 2.38 or later)
- `aarch64-linux-musl`
- `aarch64-macos`
- `x86_64-macos`
- `x86_64-windows`
- `aarch64-windows`

The macOS packages support macOS 12 or later.

Linux glibc builds require a systemd distribution providing `libsystemd.so.0` and `libudev.so.1`.

On Linux, the emulator opens a native Wayland window in a Wayland session and uses X11/XCB in an X11 session. Set `QT_QPA_PLATFORM=xcb` to use XWayland on a Wayland desktop. Keep the extracted directory intact so the launcher and its tools can find their bundled libraries.

On Windows, enable Windows Hypervisor Platform. On x86-64, use Windows 10 version 2004 or later. On ARM64, use Windows 11 24H2 with the April 2025 optional update or a later cumulative update. ARM64 AVDs always cold boot on Windows. Quick Boot is unavailable because the WHPX backend cannot save or restore the virtual interrupt controller's state. [WHPX requirements](https://www.qemu.org/docs/master/system/whpx.html)

## Download and extract

Download the Emulator ZIP from [Emulator Releases](https://github.com/aosstudio/emulator/releases/tag/latest). On macOS, remove the quarantine attribute from the downloaded ZIP **before extracting it**.

```sh
xattr -d com.apple.quarantine /path/to/aosstudio-emulator-*-macos.zip
```

Extract the ZIP into a new directory and keep the resulting `emulator/` folder intact. Run the examples from the directory containing that folder.

## Run an existing Android Studio AVD

Copy **Android SDK Location** from **Tools > SDK Manager** in Android Studio. Set `ANDROID_HOME` to that directory so the extracted launcher can find the installed system image. If you only installed the image, create an AVD for it in Device Manager. Replace `My_AVD` with a name returned by `-list-avds`. Close any running instance of that AVD before launching it again.

**Linux and macOS**

```sh
export ANDROID_HOME="/path/to/your/SDK"
./emulator/emulator -list-avds
./emulator/emulator -avd My_AVD
```

**Windows PowerShell**

```powershell
$env:ANDROID_HOME = 'C:\path\to\your\SDK'
.\emulator\emulator.exe -list-avds
.\emulator\emulator.exe -avd My_AVD
```

## Run an AOSStudio LineageOS image

Download the system image ZIP from [AVD Releases](https://github.com/aosstudio/avd/releases/tag/latest). Set `api` to the API level in the ZIP filename and `ANDROID_HOME` to an existing SDK directory or any writable directory for the image. The commands extract the image and create the AVD's two configuration files. Use your downloaded ZIP path and a device name that is new to your AVD directory. Run only the final command to start the same AVD again.

The launcher checks for a `platform-tools/` directory under the SDK root. An empty directory suffices for booting the AVD. To use `adb`, install [Platform Tools](https://github.com/aosstudio/platform-tools/releases/tag/latest) there.

**Linux and macOS**

On Apple silicon, use a native terminal session so `uname -m` reports `arm64`.

```sh
api=37

case "$(uname -m)" in
    x86_64) cpu=x86_64; abi=x86_64 ;;
    arm64|aarch64) cpu=arm64; abi=arm64-v8a ;;
esac

export ANDROID_HOME="/path/to/your/SDK"
export ANDROID_AVD_HOME="$HOME/.android/avd"
name="LineageOS_API_$api"
avd_dir="$ANDROID_AVD_HOME/$name.avd"
image_dir="system-images/android-$api/lineage"
mkdir -p "$ANDROID_HOME/$image_dir" "$ANDROID_HOME/platform-tools" "$avd_dir"
unzip "/path/to/aosstudio-lineageos-VERSION-api-${api}-ABI.zip" -d "$ANDROID_HOME/$image_dir"

printf 'avd.ini.encoding=UTF-8\npath=%s\ntarget=android-%s\n' "$avd_dir" "$api" > "$ANDROID_AVD_HOME/$name.ini"
cat > "$avd_dir/config.ini" <<EOF
abi.type=$abi
hw.cpu.arch=$cpu
hw.cpu.ncore=2
hw.ramSize=3072
hw.lcd.width=720
hw.lcd.height=1600
hw.lcd.density=280
hw.keyboard=yes
disk.dataPartition.size=6G
image.sysdir.1=$image_dir/$abi/
tag.id=lineage
tag.display=LineageOS
EOF

./emulator/emulator -avd "$name"
```

**Windows PowerShell**

```powershell
$api = 37

$arch = (Get-CimInstance Win32_Processor | Select-Object -First 1).Architecture
switch ($arch) {
    9  { $cpu = 'x86_64'; $abi = 'x86_64' }
    12 { $cpu = 'arm64'; $abi = 'arm64-v8a' }
    default { throw "Unsupported processor architecture ($arch)" }
}

$env:ANDROID_HOME = 'C:\path\to\your\SDK'
$env:ANDROID_AVD_HOME = Join-Path $HOME '.android\avd'
$name = "LineageOS_API_$api"
$avdDir = Join-Path $env:ANDROID_AVD_HOME "$name.avd"
$imageDir = "system-images/android-$api/lineage"
$imagePath = Join-Path $env:ANDROID_HOME $imageDir
$platformToolsDir = Join-Path $env:ANDROID_HOME 'platform-tools'
New-Item -ItemType Directory -Force -Path $avdDir, $imagePath, $platformToolsDir | Out-Null
tar.exe -xf "C:\path\to\aosstudio-lineageos-VERSION-api-${api}-ABI.zip" -C $imagePath

[IO.File]::WriteAllLines((Join-Path $env:ANDROID_AVD_HOME "$name.ini"), [string[]]@(
    'avd.ini.encoding=UTF-8'
    "path=$avdDir"
    "target=android-$api"
))
[IO.File]::WriteAllLines((Join-Path $avdDir 'config.ini'), [string[]]@(
    "abi.type=$abi"
    "hw.cpu.arch=$cpu"
    'hw.cpu.ncore=2'
    'hw.ramSize=3072'
    'hw.lcd.width=720'
    'hw.lcd.height=1600'
    'hw.lcd.density=280'
    'hw.keyboard=yes'
    'disk.dataPartition.size=6G'
    "image.sysdir.1=$imageDir/$abi/"
    'tag.id=lineage'
    'tag.display=LineageOS'
))

.\emulator\emulator.exe -avd $name
```

## Where device data is stored

System images stay under `<SDK>/system-images/`. Each AVD has its own configuration, writable disk for installed apps and settings (`userdata-qemu.img`), and snapshots under `~/.android/avd/<name>.avd/` by default. The adjacent `<name>.ini` records the AVD's actual location if it was created elsewhere. When you reuse an Android Studio AVD, both launchers use the same device data.

If you use a custom Android user directory, set `ANDROID_USER_HOME` to that directory. Set `ANDROID_AVD_HOME` to point directly to a custom AVD directory. Use the same settings when creating and launching the AVD. [SDK environment variables](https://developer.android.com/tools/variables)

For instructions on building the emulator from source, see the [build guide](docs/build.md).

[LICENSE](LICENSE) covers the code in this repository. Packaged components retain their respective licenses and notices.
