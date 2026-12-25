#!/usr/bin/env python3
"""Extract named files from a netlib-style shell archive without running it.

    unshar.py ARCHIVE OUTDIR NAME [NAME...]

The archive (https://www.netlib.org/benchmark/dhry-c) is a shell script made of blocks

    sed >NAME <<'//GO.SYSIN DD NAME' 's/^-//'
    -first line of the file
    -second line
    //GO.SYSIN DD NAME

Running a downloaded script is not acceptable, so this parser does what the sed command
would do (drop one leading '-' from each line) and writes only the files asked for.
"""
import re
import sys
from pathlib import Path

START = re.compile(r"^sed >(\S+) <<'(//GO\.SYSIN DD \S+)' 's/\^-//'$")


def extract(archive: Path) -> dict[str, list[str]]:
    files: dict[str, list[str]] = {}
    name = terminator = None
    body: list[str] = []
    for line in archive.read_text(encoding="latin-1").split("\n"):
        if name is None:
            m = START.match(line)
            if m:
                name, terminator, body = m.group(1), m.group(2), []
        elif line == terminator:
            files[name] = body
            name = None
        else:
            body.append(line[1:] if line.startswith("-") else line)
    if name is not None:
        raise SystemExit(f"unshar: archive ends inside {name}")
    return files


def main() -> None:
    if len(sys.argv) < 4:
        raise SystemExit(__doc__)
    archive, outdir, wanted = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3:]
    files = extract(archive)
    outdir.mkdir(parents=True, exist_ok=True)
    for name in wanted:
        if "/" in name or "\\" in name or name.startswith("."):
            raise SystemExit(f"unshar: refusing file name {name!r}")
        if name not in files:
            raise SystemExit(f"unshar: {name} not found in {archive} (has: {', '.join(files)})")
        (outdir / name).write_text("\n".join(files[name]) + "\n", encoding="latin-1", newline="\n")
        print(f"unshar: wrote {outdir / name} ({len(files[name])} lines)")


if __name__ == "__main__":
    main()
