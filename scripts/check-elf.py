"""Reject foreign ELF files in a riscv64 package payload."""

import os
from pathlib import Path
import sys


def main(root: Path) -> None:
    count = 0
    wrong = []
    for directory, _, files in os.walk(root):
        for name in files:
            path = Path(directory, name)
            if path.is_symlink() or not path.is_file():
                continue
            with path.open("rb") as stream:
                header = stream.read(20)
            if not header.startswith(b"\x7fELF"):
                continue
            count += 1
            if header[4:6] != b"\x02\x01" or header[18:20] != b"\xf3\x00":
                wrong.append(str(path.relative_to(root)))
    if wrong:
        raise SystemExit("Non-riscv64 ELF files found:\n" + "\n".join(wrong))
    if count == 0:
        raise SystemExit("Package payload did not contain any ELF files")
    print(f"Verified {count} riscv64 ELF files")


if __name__ == "__main__":
    main(Path(sys.argv[1]))
