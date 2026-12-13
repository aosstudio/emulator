import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import struct
import subprocess
import sys
import tarfile
from tempfile import mkdtemp
from typing import TypedDict
from xml.etree import ElementTree as ET
from zipfile import ZipFile

from host import host_triplet
from inputs import ROOT, Input, ReleaseAsset, fetch_all
from package import VERSION, package_name

OUT = ROOT / "out"
CACHE = OUT / "verify-inputs"
GUESTS = {
    "x86_64": ("x86_64", "x64", "kernel-6.12", "6.12.96-aosstudio"),
    "aarch64": ("arm64", "aarch64", "kernel-6.12-gz", "6.12.96-4k-aosstudio"),
}
HOST_LOADERS = {
    "x86_64-linux-gnu": "/lib64/ld-linux-x86-64.so.2",
    "x86_64-linux-musl": "/lib/ld-musl-x86_64.so.1",
    "aarch64-linux-gnu": "/lib/ld-linux-aarch64.so.1",
    "aarch64-linux-musl": "/lib/ld-musl-aarch64.so.1",
}


class Verification(TypedDict):
    sdk_source: Input
    windows_sdk_source: Input
    sdk: dict[str, ReleaseAsset]
    jdk: dict[str, ReleaseAsset]
    guest_kernel: dict[str, ReleaseAsset]


def add_emulator(feed: Path, archive: Path, host: str) -> None:
    arch = host.split("-", maxsplit=1)[0]
    (feed / archive.name).hardlink_to(archive)
    with archive.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha1").hexdigest()
    xsi = "http://www.w3.org/2001/XMLSchema-instance"
    ET.register_namespace("xsi", xsi)
    for index in sorted(feed.glob("repository2-*.xml")):
        tree = ET.parse(index)
        root = tree.getroot()
        ET.register_namespace("s", root.tag.partition("}")[0][1:])
        root.set("xmlns:g", "http://schemas.android.com/repository/android/generic/02")
        previous = root.find("./remotePackage[@path='emulator']")
        if previous is not None:
            root.remove(previous)
        package = ET.SubElement(root, "remotePackage", path="emulator")
        ET.SubElement(
            package, "type-details", {f"{{{xsi}}}type": "g:genericDetailsType"}
        )
        version = ET.SubElement(package, "revision")
        for key, value in zip(
            ("major", "minor", "micro"), VERSION.split("."), strict=True
        ):
            ET.SubElement(version, key).text = value
        ET.SubElement(package, "display-name").text = "AOSStudio Emulator"
        choice = ET.SubElement(ET.SubElement(package, "archives"), "archive")
        complete = ET.SubElement(choice, "complete")
        ET.SubElement(complete, "size").text = str(archive.stat().st_size)
        ET.SubElement(complete, "checksum", type="sha1").text = digest
        ET.SubElement(complete, "url").text = archive.name
        system = host.split("-", maxsplit=2)[1]
        ET.SubElement(choice, "host-os").text = (
            "macosx" if system == "macos" else system
        )
        # SDK Manager reports the physical ARM CPU when running under Rosetta.
        if host != "x86_64-macos":
            ET.SubElement(choice, "host-arch").text = GUESTS[arch][1]
        tree.write(index, encoding="utf-8", xml_declaration=True)


def install(work: Path, archive: Path, sdk: ReleaseAsset, jdk: ReleaseAsset) -> Path:
    host = host_triplet()
    source_archive = CACHE / (
        "sdk-source-windows.tar.gz"
        if host.endswith("-windows")
        else "sdk-source.tar.gz"
    )
    with tarfile.open(source_archive) as bundle:
        bundle.extractall(work, filter="data")
    (source,) = work.glob("sdk-*")
    for repo, entry in (("sdk", sdk), ("jdk", jdk)):
        with tarfile.open(CACHE / entry["name"]) as bundle:
            bundle.extractall(work / repo, filter="data")
    feed = work / "sdk/feed"
    add_emulator(feed, archive, host)
    release = json.loads((source / "locks/release.json").read_text())
    manager_asset = release["components"]["cmdline-tools"]["name"].replace(
        "-x86_64-linux-gnu.zip", f"-{host}.zip"
    )
    with ZipFile(feed / manager_asset) as bundle:
        bundle.extractall(work / "bootstrap")
    manager = work / "bootstrap/cmdline-tools"
    if not host.endswith("-windows"):
        (manager / "bin/sdkmanager").chmod(0o755)
    destination = work / "installed"
    interpreter = [sys.executable]
    if sys.platform == "darwin":
        interpreter[:0] = ["/usr/bin/arch", f"-{os.uname().machine}"]
    subprocess.run(
        [
            *interpreter,
            source / "scripts/install_sdk.py",
            "--feed",
            feed,
            "--destination",
            destination,
            "--jdk",
            work / "jdk",
            "--manager",
            manager,
            "--",
            "emulator",
        ],
        check=True,
    )
    emulator = destination / "emulator"
    package = ET.parse(emulator / "package.xml").getroot().find("localPackage")
    if package is None or package.attrib["path"] != "emulator":
        raise ValueError("SDK Manager did not register the emulator")
    print("SDK Manager installed the emulator.", flush=True)
    return emulator


def make_ramdisk(work: Path) -> Path:
    busybox = shutil.which("busybox.static") or shutil.which("busybox")
    if busybox is None:
        raise ValueError("Install busybox-static to test the emulator boot")
    if "Requesting program interpreter:" in subprocess.check_output(
        ["readelf", "-lW", busybox], text=True
    ):
        raise ValueError(f"The guest initramfs needs a static BusyBox: {busybox}")
    content = work / "initramfs"
    for directory in ("bin", "binder", "proc"):
        (content / directory).mkdir(parents=True)
    shutil.copyfile(busybox, content / "bin/busybox").chmod(0o755)
    shutil.copyfile(ROOT / "tests/init", content / "init").chmod(0o755)
    initramfs = work / "boot.cpio"
    with initramfs.open("wb") as output:
        subprocess.run(
            ["cpio", "--quiet", "--create", "--format=newc", "--null"],
            input=b"bin\0bin/busybox\0binder\0proc\0init\0",
            cwd=content,
            stdout=output,
            check=True,
        )
    subprocess.run(["gzip", "-n", initramfs], check=True)
    return initramfs.with_suffix(".cpio.gz")


def boot(work: Path, emulator: Path, kernel_archive: Path, arch: str) -> None:
    guest_arch, _, image_name, release = GUESTS[arch]
    kernel_member = f"prebuilts/qemu-kernel/{guest_arch}/6.12/{image_name}"
    with tarfile.open(kernel_archive) as bundle:
        images = [m for m in bundle if m.isfile() and m.name == kernel_member]
        if len(images) != 1:
            raise ValueError(f"Expected one Linux guest kernel at {kernel_member}")
        bundle.extractall(work / "guest", members=images, filter="data")
    kernel = work / "guest" / images[0].name
    ramdisk = make_ramdisk(work)
    disks = work / "images"
    for directory in (disks, work / "avd", work / "home", work / "tmp"):
        directory.mkdir()
    (work / "runtime").mkdir(mode=0o700)
    abi = {"x86_64": "x86_64", "aarch64": "arm64-v8a"}[arch]
    (disks / "source.properties").write_text(
        f"AndroidVersion.ApiLevel=37\nSystemImage.Abi={abi}\nSystemImage.TagId=default\n"
    )
    for name in ("system", "vendor", "userdata"):
        image = disks / f"{name}.img"
        with image.open("wb") as stream:
            stream.truncate(32 * 1024 * 1024)
        subprocess.run(["mke2fs", "-q", "-F", "-t", "ext4", image], check=True)
    shutil.copyfile(disks / "userdata.img", disks / "userdata-probe.img")

    log = work / "boot.log"
    mounts: tuple[tuple[str | Path, str | Path], ...] = (
        ("/usr", "/usr"),
        (emulator.parent, "/mnt/sdk"),
        (kernel, "/mnt/kernel"),
        (ramdisk, "/mnt/ramdisk.gz"),
    )
    settings = {
        "HOME": "/mnt/run/home",
        "PATH": "/usr/bin:/bin",
        "LC_ALL": "C.UTF-8",
        "ANDROID_AVD_HOME": "/mnt/run/avd",
        "ANDROID_PRODUCT_OUT": "/mnt/run/images",
        "ANDROID_BUILD_TOP": "/mnt/run",
        "ANDROID_HOME": "/mnt/sdk",
        "ANDROID_I_WANT_MY_TCG": "yes",
        "XDG_RUNTIME_DIR": "/mnt/run/runtime",
    }
    command: list[str | Path] = [
        "bwrap",
        "--unshare-all",
        "--die-with-parent",
        "--new-session",
        "--clearenv",
    ]
    for source, target in mounts:
        command.extend(["--ro-bind", source, target])
    for directory in (Path("/bin"), Path("/sbin"), Path("/lib"), Path("/lib64")):
        if directory.is_symlink():
            command.extend(["--symlink", directory.readlink(), directory])
        elif directory.is_dir():
            command.extend(["--ro-bind", directory, directory])
    command += [
        "--proc",
        "/proc",
        "--dev",
        "/dev",
        "--ro-bind-try",
        "/etc/ld.so.cache",
        "/etc/ld.so.cache",
        "--bind",
        work,
        "/mnt/run",
        "--bind",
        work / "tmp",
        "/tmp",
        "--chdir",
        "/mnt/run",
    ]
    for key, value in settings.items():
        command.extend(["--setenv", key, value])
    command += [
        "--",
        "/mnt/sdk/emulator/emulator",
        "-no-window",
        "-no-audio",
        "-no-snapshot",
        "-no-boot-anim",
        "-accel",
        "off",
        "-gpu",
        "swiftshader",
        "-show-kernel",
        "-no-metrics",
        "-memory",
        "1024",
        "-sysdir",
        "/mnt/run/images",
        "-datadir",
        "/mnt/run/images",
        "-data",
        "/mnt/run/images/userdata-probe.img",
        "-kernel",
        "/mnt/kernel",
        "-ramdisk",
        "/mnt/ramdisk.gz",
        "-qemu",
        "-no-reboot",
        # Allow instructions used by the host distribution's static BusyBox.
        "-cpu",
        "max",
    ]
    if arch == "x86_64":
        command.extend(["-bios", "/mnt/sdk/emulator/lib/pc-bios/bios-256k.bin"])
    with log.open("wb") as output:
        result = subprocess.run(
            command,
            stdout=output,
            stderr=subprocess.STDOUT,
            timeout=180,
        )
    console = log.read_text(errors="replace")
    # A kernel message can follow the init marker without a serial line break.
    marker = rf"^AOSSTUDIO_EMULATOR_BOOT_OK {re.escape(release)}(?=\n|\[ *\d+\.\d+\])"
    # The headless window system can signal itself with SIGUSR1 on guest shutdown.
    if (
        result.returncode not in (0, 128 + signal.SIGUSR1)
        or re.search(marker, console, re.MULTILINE) is None
        or "reboot: Power down" not in console
    ):
        print(console[-16000:], file=sys.stderr)
        raise ValueError(
            f"Expected BinderFS boot confirmation in {log} "
            f"(emulator exit status {result.returncode})"
        )
    print(f"Guest kernel booted with TCG. See {log}", flush=True)


def check_host_binaries(emulator: Path, host: str) -> None:
    arch = host.split("-", 1)[0]
    if host.endswith("-windows"):
        pe_machine = {"x86_64": 0x8664, "aarch64": 0xAA64}[arch]
        runtime = ("msvcp140.dll", "vcruntime140.dll")
        binaries = (
            "emulator.exe",
            "emulator-check.exe",
            "qemu-img.exe",
            f"qemu/windows-{arch}/qemu-system-aarch64-headless.exe",
            "lib64/gles_swiftshader/libEGL.dll",
            "lib64/vulkan/vk_swiftshader.dll",
            "lib64/vulkan/libvulkan_lvp.dll",
            *runtime,
            *(f"qemu/windows-{arch}/{dll}" for dll in runtime),
        )
        for binary in binaries:
            path = emulator / binary
            with path.open("rb") as stream:
                header = stream.read(64)
                if len(header) != 64 or header[:2] != b"MZ":
                    raise ValueError(f"Invalid DOS header in {path}")
                pe_offset = struct.unpack_from("<I", header, 60)[0]
                stream.seek(pe_offset)
                pe = stream.read(6)
                if pe != b"PE\0\0" + struct.pack("<H", pe_machine):
                    raise ValueError(f"Unexpected Windows PE machine in {path}")
        return
    if host.endswith("-macos"):
        mach_o = []
        for path in sorted(emulator.rglob("*")):
            if path.is_file():
                with path.open("rb") as stream:
                    if stream.read(4) in {b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe"}:
                        mach_o.append(path)
        if emulator / "emulator" not in mach_o or emulator / "qemu-img" not in mach_o:
            raise ValueError("The package is missing the macOS emulator or qemu-img")
        vulkan = emulator / "lib64/vulkan"
        kosmickrisp = vulkan / "libvulkan_kosmickrisp.dylib"
        icds = {"vk_swiftshader_icd.json": "libvk_swiftshader.dylib"}
        if arch == "aarch64":
            icds.update(
                {
                    "lvp_icd.json": "libvulkan_lvp.dylib",
                    "MoltenVK_icd.json": "libMoltenVK.dylib",
                    "libkosmickrisp_icd.json": kosmickrisp.name,
                }
            )
        for manifest, library in icds.items():
            icd = json.loads((vulkan / manifest).read_text())
            if (
                vulkan / library not in mach_o
                or icd["ICD"]["library_path"] != f"./{library}"
            ):
                raise ValueError(f"Invalid macOS Vulkan ICD {manifest}")
        if arch == "aarch64":
            # The upstream selection only loads this Metal 4 driver on capable hosts.
            mach_o.remove(kosmickrisp)
            subprocess.run(
                [
                    "bash",
                    ROOT / "build-common/scripts/check-macho.sh",
                    "arm64",
                    "26.0",
                    kosmickrisp,
                ],
                check=True,
            )
        subprocess.run(
            [
                "bash",
                ROOT / "build-common/scripts/check-macho.sh",
                "arm64" if arch == "aarch64" else arch,
                "12.0",
                *mach_o,
            ],
            check=True,
        )
        return
    qt = emulator / "lib64/qt"
    for relative in (
        "lib/libQt6WaylandClientAndroidEmu.so.6",
        "lib/libQt6WaylandEglClientHwIntegrationAndroidEmu.so.6",
        "plugins/platforms/libqwayland-genericAndroidEmu.so",
        "plugins/platforms/libqwayland-eglAndroidEmu.so",
        "plugins/platforms/libqxcbAndroidEmu.so",
        "plugins/wayland-decoration-client/libbradientAndroidEmu.so",
        "plugins/wayland-graphics-integration-client/libqt-plugin-wayland-eglAndroidEmu.so",
        "plugins/wayland-shell-integration/libxdg-shellAndroidEmu.so",
    ):
        if not (qt / relative).is_file():
            raise ValueError(f"Missing Qt window system library: {relative}")
    machine = {"x86_64": "Advanced Micro Devices X86-64", "aarch64": "AArch64"}[arch]
    loader = HOST_LOADERS[host]
    for path in sorted(emulator.rglob("*")):
        if not path.is_file():
            continue
        with path.open("rb") as stream:
            if stream.read(4) != b"\x7fELF":
                continue
        elf = subprocess.check_output(
            ["readelf", "-hldVW", path], text=True, env=os.environ | {"LC_ALL": "C"}
        )
        if not any(
            key.strip() == "Machine" and value.strip() == machine
            for key, _, value in (line.partition(":") for line in elf.splitlines())
        ):
            raise ValueError(f"Unexpected host architecture for {path}")
        if "Requesting program interpreter:" in elf and f"{loader}]" not in elf:
            raise ValueError(f"Unexpected ELF interpreter for {path}")
        if host.endswith("-musl"):
            if "Shared library: [libc.so.6]" in elf:
                raise ValueError(
                    f"glibc dependency libc.so.6 in the musl package: {path}"
                )
            provider = ""
            for line in elf.splitlines():
                if dependency := re.search(r"\bFile: (\S+)\s+Cnt:", line):
                    provider = dependency[1]
                if version := re.search(r"\bName: (GLIBC_\S+)", line):
                    # Alpine's AArch64 libgcc keeps this version for unwind symbols.
                    if host == "aarch64-linux-musl" and (provider, version[1]) == (
                        "libgcc_s.so.1",
                        "GLIBC_2.0",
                    ):
                        continue
                    raise ValueError(
                        f"glibc version {version[1]} in the musl package: {path}"
                    )
    if arch == "x86_64":
        subprocess.run(
            ["bash", ROOT / "build-common/scripts/check-x86-64-baseline.sh", emulator],
            check=True,
        )


def main() -> None:
    host = host_triplet()
    arch = host.split("-", 1)[0]
    archive = OUT / "dist" / package_name()
    if not archive.is_file():
        raise FileNotFoundError(f"Build the emulator before verification: {archive}")
    inputs: Verification = json.loads((ROOT / "locks/verification.json").read_text())
    sdk, jdk = inputs["sdk"][host], inputs["jdk"][host]
    assets = [sdk, jdk]
    macos = host.endswith("-macos")
    windows = host.endswith("-windows")
    if not macos and not windows:
        assets.append(inputs["guest_kernel"][arch])
    sdk_source = CACHE / (
        "sdk-source-windows.tar.gz" if windows else "sdk-source.tar.gz"
    )
    fetch_all(
        [(sdk_source, inputs["windows_sdk_source" if windows else "sdk_source"])]
        + [(CACHE / entry["name"], entry) for entry in assets]
    )
    work = Path(mkdtemp(prefix="verify.", dir=OUT))
    print(f"Verification directory: {work}", flush=True)
    emulator = install(work, archive, sdk, jdk)
    for name in (
        "Toren1BD.obj",
        "Toren1BD.mtl",
        "Toren1BD.posters",
        "Toren1BD_Main.png",
        "Toren1BD_Decor.png",
        "poster.png",
        "default.jpg",
        "default360.jpg",
        "default.mp4",
        "default360.mp4",
    ):
        path = emulator / "resources" / name
        if path.stat().st_size == 0:
            raise ValueError(f"Empty virtual scene resource: {path}")
    check_host_binaries(emulator, host)
    environment = os.environ | {
        "HOME": str(work),
        "ANDROID_HOME": str(emulator.parent),
        "ANDROID_USER_HOME": str(work),
    }
    suffix = ".exe" if windows else ""
    version = subprocess.check_output(
        [emulator / f"emulator{suffix}", "-version"],
        env=environment,
        text=True,
        stderr=subprocess.STDOUT,
    )
    if VERSION not in version:
        raise ValueError(f"Unexpected launcher version: {version}")
    print(version.splitlines()[0], flush=True)
    qemu_img = emulator / f"qemu-img{suffix}"
    image = work / "probe.qcow2"
    subprocess.run([qemu_img, "create", "-f", "qcow2", image, "8M"], check=True)
    subprocess.run([qemu_img, "check", image], check=True)
    if windows or macos:
        subprocess.run(
            [emulator / f"emulator{suffix}", "-list-avds"], env=environment, check=True
        )
        guests = ("aarch64",) if arch == "aarch64" else ("x86_64", "aarch64")
        for guest in guests:
            for suffix in ("", "-headless"):
                backend_env = environment
                if windows:
                    # The launcher normally supplies the bundled DLL search paths.
                    lib64 = emulator / "lib64"
                    paths = [lib64 / "qt" / "lib"] if not suffix else []
                    paths.extend((lib64 / "vulkan", lib64 / "gles_swiftshader", lib64))
                    backend_env = environment | {
                        "PATH": os.pathsep.join((*map(str, paths), environment["PATH"]))
                    }
                backend = (
                    emulator
                    / "qemu"
                    / f"{'windows' if windows else 'darwin'}-{arch}"
                    / f"qemu-system-{guest}{suffix}{'.exe' if windows else ''}"
                )
                subprocess.run([backend, "-version"], env=backend_env, check=True)
    else:
        boot(work, emulator, CACHE / inputs["guest_kernel"][arch]["name"], arch)


if __name__ == "__main__":
    main()
