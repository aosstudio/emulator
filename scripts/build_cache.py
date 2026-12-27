import argparse
from hashlib import sha256
import json
import os
from pathlib import Path

from build_common.fetch import sha256_file
from build_common.release_cache import ReleaseCache

from inputs import ROOT
from package import VERSION


COMPONENTS = (
    "qt",
    "netsim",
    "graphics-angle",
    "graphics-swiftshader-gles",
    "graphics-swiftshader-vulkan",
    "graphics-vulkan",
    "graphics-mesa",
    "windows-host-libraries",
)
OUT = ROOT / "out"


def archive_path(stage: str, host: str) -> Path:
    if stage == "firmware":
        return OUT / "components/firmware.tar.zst"
    if stage == "package":
        return OUT / "dist" / f"aosstudio-emulator-{VERSION}-{host}.zip"
    return OUT / "components" / host / f"{host}-{stage}.tar.zst"


def cache_name(stage: str, host: str, archive: Path) -> str:
    macos = host.endswith("-macos")
    windows = host.endswith("-windows")
    graphics = stage.startswith("graphics-")
    recipe = "graphics" if graphics else stage
    files = [
        ROOT / path
        for path in (
            "Makefile",
            "ci/host-deps.sh",
            "ci/run-build-container.sh",
            "scripts/archive-component.sh",
            f"scripts/build-{recipe}.sh",
            "scripts/component.sh",
            "scripts/host.py",
            "scripts/inputs.py",
        )
    ]
    common = ROOT / "build-common/python/build_common"
    files.extend((common / "fetch.py", common / "registry_cache.py"))
    sources: dict[str, object] = json.loads((ROOT / "locks/sources.json").read_text())
    inputs = {"source_date_epoch": sources["source_date_epoch"]}
    patches = ROOT / "patches"
    if windows:
        files.extend(
            ROOT / path
            for path in ("ci/windows-env.ps1", "locks/windows-toolchains.tsv")
        )
    if stage == "firmware":
        files.append(ROOT / "locks/firmware.json")
    elif stage == "qt":
        inputs["qt"] = sources["qt"]
        files.append(ROOT / "locks/qt-runtime.tsv")
        if macos or windows:
            files.extend(patches.glob("qt-*.patch"))
        else:
            files.extend(patches.glob("qtwayland-*.patch"))
    elif stage == "netsim":
        inputs.update(
            {key: value for key, value in sources.items() if key.startswith("netsim")}
        )
        verification = json.loads((ROOT / "locks/verification.json").read_text())
        inputs["jdk"] = verification["jdk"][host]
        files.append(ROOT / "scripts/glib-musl-config.sh")
        files.extend(patches.glob("netsim-*.patch"))
        files.extend(patches.glob("rules-rust-*.patch"))
    elif stage == "windows-host-libraries":
        inputs["windows-host-libraries"] = sources["windows-host-libraries"]
        files.append(ROOT / "scripts/windows-vpx-options.py")
        files.extend(patches.glob("e2fsprogs-windows-*.patch"))
    elif graphics:
        files.append(ROOT / "locks/graphics.json")
        if stage == "graphics-mesa" and host.endswith("-musl"):
            files.extend(patches.glob("mesa-*.patch"))
        if stage == "graphics-mesa" and windows:
            inputs["mesa-windows"] = sources[f"mesa-windows-{host.split('-')[0]}"]
            files.append(ROOT / "scripts/build-mesa-windows.sh")
        if stage == "graphics-vulkan" and host == "aarch64-macos":
            inputs["macos_moltenvk"] = sources["macos_moltenvk"]
            inputs["macos_vulkan_drivers"] = sources["macos_vulkan_drivers"]
            files.append(ROOT / "scripts/build-macos-vulkan-drivers.sh")
            files.extend(patches.glob("moltenvk-*.patch"))
        for prefix in ("angle", "glslang", "gn", "robin-hood", "swiftshader", "vulkan"):
            files.extend(patches.glob(f"{prefix}-*.patch"))
    else:
        inputs["core"] = sources["core"]
        if "-linux-" in host:
            files.extend(
                (
                    ROOT / "scripts/linux_runtime.py",
                    common / "linux_runtime.py",
                    common / "elf.py",
                    common / "native.py",
                    ROOT / f"build-common/linux-runtime/{host}.tsv",
                )
            )
            if host.endswith("-musl"):
                files.append(ROOT / "build-common/linux-runtime/musl-notices.tsv")
        inputs["virtualscene"] = sources["virtualscene"]
        scene = ROOT / "assets/virtualscene"
        files.extend(
            scene / name
            for name in (
                "default.jpg",
                "default360.jpg",
                "default.mp4",
                "default360.mp4",
                "ATTRIBUTION.md",
            )
        )
        if macos:
            inputs["macos"] = sources["macos"]
        if host == "aarch64-macos":
            inputs["macos_lld"] = sources["macos_lld"]
        platform_recipe = (
            "darwin-system-deps.cmake" if macos else "linux-system-deps.cmake"
        )
        if windows:
            platform_recipe = "windows-system-deps.cmake"
            files.append(ROOT / "scripts/build-package-windows.sh")
        files.extend(
            ROOT / "scripts" / name
            for name in ("glib-musl-config.sh", platform_recipe, "package.py")
        )
        files.extend(patches.glob("*.patch"))
        if host == "aarch64-windows":
            files.extend((patches / "windows-arm64").glob("*.patch"))
        files.append(archive_path("firmware", host))
        components = set(COMPONENTS)
        if macos:
            components.remove("graphics-mesa")
        if not windows:
            components.remove("windows-host-libraries")
        files.extend(archive_path(component, host) for component in sorted(components))
    records = {path.relative_to(ROOT).as_posix(): sha256_file(path) for path in files}
    if windows:
        toolchain = os.environ["RUNNER_OS"] + ":" + os.environ["ImageVersion"]
    else:
        toolchain = os.environ["DEVELOPER_DIR" if macos else "HOST_IMAGE"]
    key = json.dumps([toolchain, inputs, records], sort_keys=True)
    return f"{sha256(key.encode()).hexdigest()}-{archive.name}"


def output(name: str, value: str) -> None:
    with Path(os.environ["GITHUB_OUTPUT"]).open("a") as stream:
        print(f"{name}={value}", file=stream)


def branch_cache() -> ReleaseCache:
    return ReleaseCache(
        os.environ["GITHUB_REPOSITORY"],
        os.environ["GITHUB_REF_NAME"],
        project="Emulator",
    )


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Reuse Emulator build outputs from a branch draft Release."
    )
    parser.add_argument("command", choices=("open", "restore", "store"))
    parser.add_argument(
        "stage", nargs="?", choices=("firmware", *COMPONENTS, "package")
    )
    args = parser.parse_args()
    if args.command == "open":
        output("release", str(branch_cache().ensure()))
        return
    if args.stage is None:
        parser.error("Specify a build stage")

    host = os.environ["EMU_HOST"]
    archive = archive_path(args.stage, host)
    release = os.environ["CACHE_RELEASE"]
    if args.command == "restore":
        output("asset", archive.name)
        hit = False
        if release:
            cache = branch_cache()
            name = cache_name(args.stage, host, archive)
            output("name", name)
            if receipt := cache.lookup(int(release), name):
                archive.parent.mkdir(parents=True, exist_ok=True)
                cache.fetch(receipt, archive)
                print(f"Restored {archive.name} from draft release {release}")
                hit = True
        if not hit:
            print(f"Build {archive.name}")
        output("hit", str(hit).lower())
    else:
        branch_cache().store(int(release), os.environ["CACHE_ASSET"], archive)
        print(f"Saved {archive.name} to draft release {release}")


if __name__ == "__main__":
    main()
