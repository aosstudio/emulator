import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import shutil
import stat
from struct import Struct, pack_into, unpack_from
from tempfile import TemporaryDirectory
from typing import cast
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

from host import host_triplet
from inputs import ROOT, source_epoch

VERSION: str = json.loads((ROOT / "locks/sources.json").read_bytes())["version"]
EMULATOR_ICON_NOTICE = (
    b"\n\nEmulator window icon\n\n"
    b"The Android robot in the Emulator icon is adapted from work created and shared by Google "
    b"under the Creative Commons Attribution 3.0 Unported License.\n"
    b"https://creativecommons.org/licenses/by/3.0/\n"
)


def package_name() -> str:
    return f"aosstudio-emulator-{VERSION}-{host_triplet(cross_compile=True)}.zip"


def normalize_windows_pe(image: bytearray) -> None:
    """Make PE32+ import hints and ARM64 file alignment reproducible."""
    if image[:2] != b"MZ":
        return
    pe = unpack_from("<I", image, 0x3C)[0]
    header = pe + 24
    if image[pe : pe + 4] != b"PE\0\0" or unpack_from("<H", image, header)[0] != 0x20B:
        return
    directory_count = unpack_from("<I", image, header + 108)[0]
    directories = header + 112
    checksum = unpack_from("<I", image, header + 64)[0]
    if checksum or (
        directory_count > 4 and any(unpack_from("<II", image, directories + 4 * 8))
    ):
        return
    section_count = unpack_from("<H", image, pe + 6)[0]
    section_table = header + unpack_from("<H", image, pe + 20)[0]
    sections = [
        cast(
            tuple[int, int, int, int],
            unpack_from("<IIII", image, section_table + i * 40 + 8),
        )
        for i in range(section_count)
    ]

    def file_offset(rva: int) -> int:
        for _, address, size, offset in sections:
            if address <= rva < address + size:
                return offset + rva - address
        raise ValueError(f"PE import RVA lies outside its sections: {rva:#x}")

    # Import names remain intact. The loader uses them when the hint misses.
    for directory, fields, lookup_index in ((1, "<5I", 0), (13, "<8I", 4)):
        if directory >= directory_count:
            continue
        rva, size = unpack_from("<II", image, directories + directory * 8)
        if not rva or not size:
            continue
        descriptor = Struct(fields)
        table = file_offset(rva)
        for entry in descriptor.iter_unpack(image[table : table + size]):
            lookup_rva = entry[lookup_index]
            if not lookup_rva or (directory == 13 and not entry[0] & 1):
                continue
            lookup = file_offset(lookup_rva)
            while thunk := unpack_from("<Q", image, lookup)[0]:
                if not thunk & (1 << 63):
                    pack_into("<H", image, file_offset(thunk), 0)
                lookup += 8

    if unpack_from("<H", image, pe + 4)[0] != 0xAA64:
        return

    # SizeOfRawData rounds the section up to FileAlignment on disk.
    file_alignment = unpack_from("<I", image, header + 36)[0]
    for virtual_size, _, raw_size, offset in sections:
        padding = raw_size - virtual_size
        end = offset + raw_size
        if (
            offset
            and virtual_size
            and 0 < padding < file_alignment
            and end <= len(image)
        ):
            image[end - padding : end] = bytes(padding)


def package(source: Path) -> Path:
    source = source.resolve(strict=True)
    properties = (source / "source.properties").read_text().splitlines()
    if f"Pkg.Revision={VERSION}" not in properties:
        raise ValueError(f"Expected emulator version {VERSION}")
    dist = ROOT / "out/dist"
    dist.mkdir(parents=True, exist_ok=True)
    name = package_name()
    windows = name.endswith("-windows.zip")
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
                if path == source / "NOTICE.txt":
                    archive.writestr(entry, target.read_bytes() + EMULATOR_ICON_NOTICE)
                    continue
                entry.file_size = target.stat().st_size
                with archive.open(entry, "w") as member:
                    if windows and path.suffix.lower() in {".exe", ".dll"}:
                        image = bytearray(target.read_bytes())
                        normalize_windows_pe(image)
                        member.write(image)
                    else:
                        with target.open("rb") as payload:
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
