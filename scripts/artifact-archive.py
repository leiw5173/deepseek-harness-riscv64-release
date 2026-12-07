"""Collect Git inputs and portable build products, excluding x64 dependencies."""

from pathlib import Path
import subprocess
import sys
import tarfile


def main(source: Path, output: Path) -> None:
    raw = subprocess.check_output(["git", "ls-files", "-z"], cwd=source)
    tracked = [Path(path.decode()) for path in raw.split(b"\0") if path]
    packages = {path.parent for path in tracked if path.name == "package.json"}
    files = {path for path in tracked if (source / path).is_file() or (source / path).is_symlink()}
    for package in packages:
        for directory in ("lib", "dist", "build"):
            for path in (source / package / directory).rglob("*"):
                if not path.is_file() or path.is_symlink():
                    continue
                relative = path.relative_to(source)
                if "node_modules" in relative.parts or path.suffix in {".node", ".exe", ".dll", ".dylib", ".so"}:
                    continue
                with path.open("rb") as stream:
                    if stream.read(4) == b"\x7fELF":
                        continue
                files.add(relative)
    if not {Path("apps/cli/lib/bin.js"), Path("apps/web/dist/index.html")}.issubset(files):
        raise SystemExit("Required CLI and Web assets are missing")
    with tarfile.open(output, "w:gz", compresslevel=3) as archive:
        for file in sorted(files):
            archive.add(source / file, arcname=file.as_posix(), recursive=False)


if __name__ == "__main__":
    main(Path(sys.argv[1]), Path(sys.argv[2]))
