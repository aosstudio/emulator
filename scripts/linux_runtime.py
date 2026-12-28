"""Bundle Linux host libraries, including Emulator's private Qt and Mesa builds."""

from pathlib import Path
import shutil
import sys
from tempfile import TemporaryDirectory

from build_common.elf import elf_files
from build_common.linux_runtime import bundle, runtime_inputs
from host import host_triplet


def install(root: Path, host: str) -> None:
    lib = root / "lib64"
    software = lib / "gles_llvmpipe"
    with TemporaryDirectory(dir=root.parent, prefix="runtime.") as tmp:
        source = runtime_inputs(
            "emulator", host, Path(tmp), root / "licenses/linux-runtime"
        )
        if host.endswith("-musl"):
            # The ZIP contains regular files, not Mesa's SONAME symlinks.
            for name in ("libGL.so", "libEGL.so", "libgbm.so"):
                shutil.copyfile(software / name, source / (name + ".1"))
        bundle(
            root,
            host,
            elf_files(root),
            source,
            lib / "runtime",
            [lib, lib / "qt/lib", software],
        )


if __name__ == "__main__":
    install(Path(sys.argv[1]).resolve(), host_triplet())
