import argparse
import concurrent.futures
import hashlib
import json
from pathlib import Path
import re
import subprocess
import tarfile
import tomllib


parser = argparse.ArgumentParser(description="Recover source inputs for sharp-libvips 1.3.4 riscv64")
parser.add_argument("directory", type=Path, help="directory containing recipe.tar.gz and riscv64-build.log")
root = parser.parse_args().directory.resolve(strict=True)
source = root / "sources"
source.mkdir(exist_ok=True)
build = "https://github.com/lovell/sharp-libvips/actions/runs/36315646015/job/108609814123"
recipe_version = "ebb95f8add54eee8bed840e3fb587e4cbec857d7"


def download(item):
    name, url, checksum = item
    target = source / name
    if not target.is_file():
        pending = target.with_name(target.name + ".download")
        try:
            subprocess.run(
                ["curl", "-fsSL", "--retry", "2", "--connect-timeout", "10", "--max-time", "150",
                 url, "-o", str(pending)],
                check=True,
            )
            pending.replace(target)
        finally:
            pending.unlink(missing_ok=True)
    with target.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    if checksum and digest != checksum:
        target.unlink()
        raise ValueError(f"Checksum mismatch: {name}")
    return {"file": name, "url": url, "sha256": digest}


with tarfile.open(root / "recipe.tar.gz") as recipe:
    path = "sharp-libvips-1.3.4/"
    versions = dict(line.split("=", 1) for line in
                    recipe.extractfile(path + "versions.properties").read().decode().splitlines()
                    if line.startswith("VERSION_"))
    script = recipe.extractfile(path + "build/posix.sh").read().decode()


def expand_url(template):
    url = re.sub(r"\$\(without_patch \$(VERSION_\w+)\)",
                 lambda match: versions[match[1]].rsplit(".", 1)[0], template)
    url = re.sub(r"\$\(without_prerelease \$(VERSION_\w+)\)",
                 lambda match: versions[match[1]].rsplit("-", 1)[0], url)
    url = re.sub(r"\$\{(VERSION_\w+)//\./([-_])\}",
                 lambda match: versions[match[1]].replace(".", match[2]), url)
    url = re.sub(r"\$\{(VERSION_\w+)\}", lambda match: versions[match[1]], url)
    if "$" in url:
        raise ValueError(f"Unexpanded URL: {url}")
    return url


native = {}
for template in re.findall(r"\$CURL (https://.*?) \| (?:tar|patch) ", script):
    if "VERSION_PROXY_LIBINTL" in template or "VERSION_HIGHWAY" in template:
        continue  # Linux glibc and WITHOUT_HIGHWAY=true for the published riscv64 binary.
    url = expand_url(template)
    name = url.rsplit("/", 1)[1]
    if name in native and native[name] != url:
        raise ValueError(f"Duplicate archive name: {name}")
    native[name] = url


def checked_downloads(items):
    with concurrent.futures.ThreadPoolExecutor(max_workers=3) as executor:
        results = list(executor.map(download, items))
    print(f"Verified {len(results)} source files", flush=True)
    return results


manifest = checked_downloads(sorted((name, url, None) for name, url in native.items()))
rsvg_name = f"librsvg-{versions['VERSION_RSVG']}.tar.xz"
with tarfile.open(source / rsvg_name) as rsvg:
    lock = tomllib.loads(rsvg.extractfile(rsvg_name.removesuffix(".tar.xz") + "/Cargo.lock").read().decode())
    registry = {(item["name"], item["version"]): item["checksum"] for item in lock["package"]
                if item.get("source", "").startswith("registry+")}

log = (root / "riscv64-build.log").read_text(encoding="utf-8-sig")
after_update = log.split("Locking 0 packages to highest Rust 1.92.0 compatible versions", 1)[1]
used = set(re.findall(r"\bDownloaded ([\w-]+) v([\w.+-]+)", after_update))
compiled = set(re.findall(r"\bCompiling ([\w-]+) v([\w.+-]+)", after_update))
used.update(compiled & registry.keys())
if len(used) < 50 or not used <= registry.keys():
    raise ValueError(f"Unexpected Rust source list: {len(used)} crates, unmatched {used - registry.keys()}")
crate_items = [(f"{name}-{version}.crate", f"https://static.crates.io/crates/{name}/{name}-{version}.crate",
                registry[(name, version)]) for name, version in sorted(used)]
manifest.extend(checked_downloads(crate_items))
(source / "manifest.json").write_text(json.dumps({
    "upstream_commit": recipe_version, "build_job": build, "sources": manifest,
}, indent=2) + "\n", encoding="utf-8")
