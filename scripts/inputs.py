import argparse
from base64 import b64decode
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
from tempfile import TemporaryDirectory
import tomllib
from typing import TypedDict

from build_common.fetch import fetch_verified, sha256_file

from host import host_triplet

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / "out/inputs"


class Input(TypedDict, total=False):
    url: str
    sha256: str
    tree_sha256: str
    encoding: str
    archive: str
    tree_root: str
    directory: str
    file: str
    overlay: bool
    members: list[str]
    license: str


class ReleaseAsset(Input):
    name: str


def source_epoch() -> int:
    return int(
        json.loads((ROOT / "locks/sources.json").read_text())["source_date_epoch"]
    )


def tree_sha256(path: Path) -> str:
    # Gitiles repacks archives with variable tar and gzip metadata.
    members: dict[str, tuple[str, int, str]] = {}
    with tarfile.open(path) as archive:
        for member in archive:
            if member.isdir():
                continue
            name = member.name.removeprefix("./")
            if name in members:
                raise ValueError(f"Repeated path in {path.name}: {name}")
            if member.isfile():
                source = archive.extractfile(member)
                if source is None:
                    raise ValueError(f"Unreadable member: {name}")
                with source:
                    content = hashlib.sha256(source.read()).hexdigest()
            elif member.issym():
                content = member.linkname
            else:
                raise ValueError(f"Unexpected source archive member: {name}")
            members[name] = (member.type.decode("ascii"), member.mode & 0o777, content)
    return hashlib.sha256(
        json.dumps(members, sort_keys=True).encode("utf-8")
    ).hexdigest()


def fetch(destination: Path, entry: Input) -> None:
    if "tree_sha256" in entry:
        digest, expected = tree_sha256, entry["tree_sha256"]
    else:
        digest, expected = sha256_file, entry["sha256"]

    def checksum(path: Path) -> str:
        try:
            return digest(path)
        except (EOFError, tarfile.ReadError):
            if path == destination:
                return ""
            raise

    url = entry["url"]
    if url.startswith("https://ghcr.io/v2/homebrew/core/"):
        if destination.is_file() and checksum(destination) == expected:
            return
        destination.parent.mkdir(parents=True, exist_ok=True)
        with TemporaryDirectory(
            prefix=".download-", dir=destination.parent
        ) as directory:
            temporary = Path(directory) / destination.name
            # GitHub's public Homebrew blobs accept the anonymous registry token.
            subprocess.run(
                [
                    "curl",
                    "--disable",
                    "--fail",
                    "--silent",
                    "--show-error",
                    "--location",
                    "--proto",
                    "=https",
                    "--proto-redir",
                    "=https",
                    "--retry",
                    "3",
                    "--header",
                    "Authorization: Bearer QQ==",
                    "--output",
                    temporary,
                    url,
                ],
                check=True,
            )
            if checksum(temporary) != expected:
                raise ValueError(f"SHA-256 mismatch for {url}")
            temporary.replace(destination)
        return

    for attempt in range(1, 4):
        try:
            fetch_verified(
                destination,
                entry["url"],
                expected,
                checksum=checksum,
                transform=b64decode if entry.get("encoding") == "base64" else None,
            )
        except (EOFError, tarfile.ReadError) as error:
            if attempt == 3:
                raise ValueError(f"Incomplete archive from {entry['url']}") from error
            print(f"Retrying incomplete archive from {entry['url']}", file=sys.stderr)
        else:
            return


def fetch_all(downloads: list[tuple[Path, Input]]) -> None:
    with ThreadPoolExecutor(max_workers=8) as executor:
        for job in [executor.submit(fetch, dest, spec) for dest, spec in downloads]:
            job.result()


def native_netsim_bootstrap(
    records: dict[str, dict[str, Input]], host: str
) -> dict[str, Input]:
    arch = host.split("-", maxsplit=1)[0]
    macos = host.endswith("-macos")
    windows = host.endswith("-windows")
    if macos:
        target_triple = f"{arch}-apple-darwin"
    elif windows:
        target_triple = f"{arch}-pc-windows-msvc"
    else:
        target_triple = f"{arch}-unknown-linux-{host.rsplit('-', maxsplit=1)[1]}"
    bootstrap = records["netsim_bootstrap"]
    native = records["netsim_native"]
    channel = bootstrap["channel-rust-1.94.1.toml"]
    manifest = CACHE / channel["archive"]
    fetch(manifest, channel)
    with manifest.open("rb") as stream:
        packages = tomllib.load(stream)["pkg"]
    if macos:
        go = native[f"go_darwin_{arch}"]
    elif windows:
        go = native[f"go_windows_{arch}"]
    elif arch == "aarch64":
        go = native["go_arm64"]
    else:
        go = bootstrap["go"]
    result = {
        "bazel": native[host],
        "go": go,
        "rust-channel": channel,
    }
    for part in (
        "rustc",
        "cargo",
        "rust-std",
        "rustfmt-preview",
        "clippy-preview",
        "llvm-tools-preview",
    ):
        target = packages[part]["target"][target_triple]
        url = target["xz_url"]
        filename = url.rsplit("/", 1)[-1]
        result[part] = {
            "archive": filename,
            "file": f"dist/{filename}",
            "url": url,
            "sha256": target["xz_hash"],
        }
    return result


def stage(component: str, destination: Path) -> None:
    inputs: dict[str, Input]
    if component in {"graphics", "firmware"} or component.startswith("graphics-"):
        lock = component.split("-", maxsplit=1)[0]
        inputs = json.loads((ROOT / f"locks/{lock}.json").read_text(encoding="utf-8"))
        if component.startswith("graphics-"):
            source_roots = {
                "graphics-angle": {"angle", "gn"},
                "graphics-swiftshader-gles": {"swiftshader-gles"},
                "graphics-swiftshader-vulkan": {"swiftshader-vulkan"},
                "graphics-vulkan": {
                    "loader",
                    "loader-headers",
                    "SPIRV-Headers",
                    "SPIRV-Tools",
                    "Vulkan-Headers",
                    "Vulkan-Utility-Libraries",
                    "Vulkan-ValidationLayers",
                    "VulkanTools",
                    "glslang",
                    "jsoncpp",
                    "robin-hood-hashing",
                    "valijson",
                },
                "graphics-mesa": {"mesa", "llvm21"}
                if host_triplet(cross_compile=True).endswith("-musl")
                else {"mesa"},
            }[component]
            inputs = {
                name: entry
                for name, entry in inputs.items()
                if Path(entry["directory"]).parts[0] in source_roots
            }
            if component == "graphics-angle" and not host_triplet(
                cross_compile=True
            ).endswith("-macos"):
                del inputs["angle-glslang"], inputs["angle-SPIRV-Cross"]
            if component == "graphics-vulkan" and sys.platform == "win32":
                for name in (
                    "VulkanTools",
                    "jsoncpp",
                    "robin-hood-hashing",
                    "valijson",
                ):
                    del inputs[name]
    else:
        records: dict[str, dict[str, Input]] = json.loads(
            (ROOT / "locks/sources.json").read_text(encoding="utf-8")
        )
        inputs = records[component]
        if component == "qt" and "-linux-" not in host_triplet(cross_compile=True):
            del inputs["qtwayland"]
        if component == "windows-host-libraries":
            shared = {
                name: records["core"][name] for name in ("ffmpeg", "x264", "pixman")
            }
            inputs = shared | records["macos"] | inputs
        if component == "netsim_bootstrap":
            host = host_triplet(cross_compile=True)
            if host != "x86_64-linux-gnu":
                inputs = native_netsim_bootstrap(records, host)
            verification = json.loads((ROOT / "locks/verification.json").read_text())
            jdk: ReleaseAsset = verification["jdk"][host]
            inputs["jdk"] = {
                "url": jdk["url"],
                "sha256": jdk["sha256"],
                "archive": jdk["name"],
                "file": "jdk.tar.gz",
                "license": "GPL-2.0-only WITH Classpath-exception-2.0 and upstream notices",
            }
        if (
            component == "netsim"
            and host_triplet(cross_compile=True) != "x86_64-linux-gnu"
        ):
            inputs = {
                name: entry
                for name, entry in inputs.items()
                if not entry.get("directory", "").startswith(
                    ("prebuilts/clang/", "prebuilts/gcc/")
                )
            }
    fetch_all([(CACHE / entry["archive"], entry) for entry in inputs.values()])
    registry_modules: set[str] = set()
    if component == "netsim" and sys.platform == "win32":
        source = inputs["tools__netsim"]["archive"]
        with tarfile.open(CACHE / source) as archive:
            stream = archive.extractfile("MODULE.bazel.lock")
            if stream is None:
                raise ValueError("Missing Netsim module lock")
            with stream:
                registry_files = json.load(stream)["registryFileHashes"]
        registry_modules = {
            url.split("/modules/", maxsplit=1)[1].split("/", maxsplit=1)[0]
            for url in registry_files
            if "/modules/" in url
        }
    destination.mkdir(parents=True, exist_ok=True)
    for entry in inputs.values():
        if "file" in entry:
            target = destination / entry["file"]
            target.parent.mkdir(parents=True, exist_ok=True)
            source = CACHE / entry["archive"]
            if sys.platform == "win32" and component in (
                "netsim_bootstrap",
                "netsim_dist",
            ):
                # These staged archives are read-only and share the build volume.
                target.hardlink_to(source)
            else:
                shutil.copyfile(source, target)
            continue
        target = destination / entry["directory"]
        if target.exists() and not entry.get("overlay", False):
            raise FileExistsError(target)
        with tarfile.open(CACHE / entry["archive"]) as archive:
            members = entry.get("members")
            selected = (
                (
                    member
                    for member in archive
                    if any(
                        member.name == name or member.name.startswith(f"{name}/")
                        for name in members
                    )
                )
                if members is not None
                else None
            )
            if component == "windows-host-libraries" and entry["directory"].endswith(
                "/e2fsprogs"
            ):
                selected = (
                    member for member in archive if member.name != "RELEASE-NOTES"
                )
            if component == "graphics-swiftshader-gles" and sys.platform == "win32":
                # The GLES libraries use LLVM's sources without building its test suite.
                llvm_tests = "third_party/llvm-7.0/llvm/test"
                selected = (
                    member
                    for member in archive
                    if member.name != llvm_tests
                    and not member.name.startswith(f"{llvm_tests}/")
                )
            if "tree_root" in entry:
                if registry_modules and entry["directory"] == "registry":
                    prefix = f"{entry['tree_root']}/modules/"
                    selected = (
                        member
                        for member in archive
                        if not member.name.startswith(prefix)
                        or member.name[len(prefix) :].split("/", maxsplit=1)[0]
                        in registry_modules
                    )
                if sys.platform == "win32" and entry["directory"] == "loader":
                    # The runtime loader does not use the fuzz-test corpus.
                    corpus = f"{entry['tree_root']}/tests/framework/data"
                    selected = (
                        member
                        for member in archive
                        if member.name != corpus
                        and not member.name.startswith(f"{corpus}/")
                    )
                if sys.platform == "win32" and entry["directory"].endswith("/glam"):
                    # Netsim uses the library without its callgrind benchmarks.
                    benches = f"{entry['tree_root']}/benches"
                    selected = (
                        member
                        for member in archive
                        if member.name != benches
                        and not member.name.startswith(f"{benches}/")
                    )
                with TemporaryDirectory(dir=destination) as temporary:
                    work = Path(temporary)
                    extracted = work / entry["tree_root"]
                    qt_license = "LICENSES/GPL-2.0-or-later.txt"
                    copy_qt_license = (
                        sys.platform == "win32" and entry["directory"] == "qtbase"
                    )
                    if copy_qt_license:
                        alias = f"{entry['tree_root']}/{qt_license}"
                        selected = (
                            member for member in archive if member.name != alias
                        )
                    archive.extractall(work, members=selected, filter="data")
                    if copy_qt_license:
                        shutil.copyfile(
                            extracted / "LICENSES/GPL-2.0-only.txt",
                            extracted / qt_license,
                        )
                    target.parent.mkdir(parents=True, exist_ok=True)
                    if target.exists():
                        shutil.copytree(
                            extracted, target, dirs_exist_ok=True, symlinks=True
                        )
                    else:
                        extracted.rename(target)
            else:

                def in_project(
                    member: tarfile.TarInfo, path: str
                ) -> tarfile.TarInfo | None:
                    name = Path(member.name)
                    if name.is_absolute() or ".." in name.parts:
                        raise ValueError(f"Unexpected member path: {member.name}")
                    prefix = Path(entry["directory"])
                    link = (
                        str(prefix / member.linkname)
                        if member.islnk()
                        else member.linkname
                    )
                    relocated = member.replace(name=str(prefix / name), linkname=link)
                    return tarfile.data_filter(relocated, path)

                archive.extractall(destination, members=selected, filter=in_project)


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Fetch and extract locked build inputs."
    )
    parser.add_argument("component")
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    stage(args.component, args.destination)


if __name__ == "__main__":
    main()
