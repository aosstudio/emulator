import argparse
from datetime import datetime, timezone
from pathlib import Path
import shutil
import stat
from tempfile import TemporaryDirectory
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

from host import host_triplet
from inputs import ROOT, source_epoch

VERSION = "37.3.10"


def package_name() -> str:
    return f"aosstudio-emulator-{VERSION}-{host_triplet(cross_compile=True)}.zip"


def package(source: Path) -> Path:
    source = source.resolve(strict=True)
    properties = (source / "source.properties").read_text().splitlines()
    if f"Pkg.Revision={VERSION}" not in properties:
        raise ValueError(f"Expected emulator version {VERSION}")
    dist = ROOT / "out/dist"
    dist.mkdir(parents=True, exist_ok=True)
    name = package_name()
    instant = datetime.fromtimestamp(source_epoch(), timezone.utc)
    timestamp = (
        instant.year,
        instant.month,
        instant.day,
        instant.hour,
        instant.minute,
        instant.second,
    )
    with TemporaryDirectory(dir=dist, prefix=".emulator-") as directory:
        output = Path(directory) / name
        with ZipFile(output, "x") as archive:
            for path in sorted(source.rglob("*")):
                target = path.resolve(strict=True)
                if not target.is_relative_to(source):
                    raise ValueError(
                        f"Package member resolves outside the package: {path}"
                    )
                if path.is_dir():
                    continue
                mode = target.stat().st_mode
                if not stat.S_ISREG(mode):
                    raise ValueError(f"Expected a regular file: {path}")
                entry = ZipInfo(
                    (Path("emulator") / path.relative_to(source)).as_posix(),
                    date_time=timestamp,
                )
                entry.compress_type = ZIP_DEFLATED
                entry.compress_level = 4
                entry.external_attr = (
                    stat.S_IFREG | (0o755 if mode & 0o111 else 0o644)
                ) << 16
                entry.file_size = target.stat().st_size
                with target.open("rb") as payload, archive.open(entry, "w") as member:
                    shutil.copyfileobj(payload, member, 1024 * 1024)
        return output.replace(dist / name)


def main() -> None:
    parser = argparse.ArgumentParser(description="Package the source-built emulator.")
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("source", type=Path, nargs="?")
    action.add_argument("--name", action="store_true")
    args = parser.parse_args()
    if args.name:
        print(package_name())
    else:
        print(package(args.source))


if __name__ == "__main__":
    main()
