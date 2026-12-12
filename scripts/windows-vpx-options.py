from pathlib import Path
import re
import sys

FLAGS = {
    "ssse3": "/clang:-mssse3",
    "sse4": "/clang:-msse4.1",
    "avx2": "/arch:AVX2",
}


def compile_options(match: re.Match[str]) -> str:
    block = re.sub(r"\s*<AdditionalOptions>[^<]*</AdditionalOptions>", "", match[0])
    flags = FLAGS[match["feature"]]
    return block.replace(
        "</ClCompile>",
        f"<AdditionalOptions>{flags}</AdditionalOptions>\n        </ClCompile>",
    )


def set_options(project: Path) -> None:
    pattern = (
        r'<ClCompile\s+Include="[^"]*_(?P<feature>ssse3|sse4|avx2)\.c"'
        r"[^>]*>(?:[^<]|<(?!/ClCompile>))*</ClCompile>"
    )
    content, count = re.subn(
        pattern, compile_options, project.read_text(encoding="utf-8")
    )
    if not count:
        raise ValueError(f"Could not find x86 SIMD files in {project}")
    project.write_text(content, encoding="utf-8", newline="\n")


if __name__ == "__main__":
    set_options(Path(sys.argv[1]))
