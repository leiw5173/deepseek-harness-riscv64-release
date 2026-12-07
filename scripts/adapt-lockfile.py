"""Add the riscv64 workspace link without regenerating upstream resolutions."""

from pathlib import Path
import re
import sys


def insert_before(text: str, anchor: str, entry: str) -> str:
    if text.count(anchor) != 1 or entry in text:
        raise SystemExit(f"Review upstream lockfile entry: {anchor.strip()}")
    return text.replace(anchor, entry + anchor, 1)


path = Path(sys.argv[1])
lock = path.read_text(encoding="utf-8")
lock = insert_before(
    lock,
    "      '@deepseek-ai/node-addon-system-linux-x64':\n"
    "        specifier: workspace:~\n"
    "        version: link:../linux-x64\n",
    "      '@deepseek-ai/node-addon-system-linux-riscv64':\n"
    "        specifier: workspace:~\n"
    "        version: link:../linux-riscv64\n",
)
lock = insert_before(
    lock,
    "  native/system/packages/linux-x64: {}\n",
    "  native/system/packages/linux-riscv64: {}\n\n",
)
versions = set(re.findall(r"^  node-addon-require-builtin@(\d+\.\d+\.\d+):$", lock, re.M))
if len(versions) != 1:
    raise SystemExit("Expected a single locked node-addon-require-builtin version")
path.write_text(lock, encoding="utf-8")
print(versions.pop())
