"""Resolve a published DeepSeek Harness release to an immutable Git commit."""

import argparse
import json
import os
from pathlib import Path
import re
import subprocess
from urllib.error import HTTPError
from urllib.request import Request, urlopen


REPO = "deepseek-ai/deepseek-harness"
GIT_URL = f"https://github.com/{REPO}.git"
API = f"https://api.github.com/repos/{REPO}/releases"
TAG_PATTERN = re.compile(r"dsh-v(\d+)\.(\d+)\.(\d+)(?:-(alpha|beta|rc)\.(\d+))?\Z")
STAGE = {"alpha": 0, "beta": 1, "rc": 2, None: 3}


def request(url):
    headers = {"Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28"}
    if token := os.environ.get("GITHUB_TOKEN"):
        headers["Authorization"] = f"Bearer {token}"
    with urlopen(Request(url, headers=headers), timeout=20) as response:
        return json.load(response)


def release_key(release):
    match = TAG_PATTERN.fullmatch(release["tag_name"])
    major, minor, patch, stage, build = match.groups()
    return int(major), int(minor), int(patch), STAGE[stage], int(build or 0)


def select(releases, channel):
    return max((item for item in releases if not item["draft"] and TAG_PATTERN.fullmatch(item["tag_name"])
                and (channel == "preview" or (not item["prerelease"] and "-" not in item["tag_name"][5:]))),
               key=release_key, default=None)


def commit(tag):
    reference = f"refs/tags/{tag}"
    output = subprocess.check_output(["git", "ls-remote", GIT_URL, reference, reference + "^{}"], text=True,
                                     timeout=35)
    refs = dict((ref, sha) for sha, ref in (line.split() for line in output.splitlines()))
    sha = refs.get(reference + "^{}") or refs.get(reference)
    if not sha or not re.fullmatch(r"[0-9a-f]{40}", sha):
        raise SystemExit(f"Could not resolve the commit behind {tag}")
    return sha


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--tag")
    parser.add_argument("--channel", choices=("preview", "stable"), default="preview")
    args = parser.parse_args()
    if args.tag and not TAG_PATTERN.fullmatch(args.tag):
        parser.error("--tag must be an upstream dsh-v release tag")
    try:
        releases = [request(f"{API}/tags/{args.tag}")] if args.tag else request(f"{API}?per_page=100")
    except HTTPError as error:
        raise SystemExit(f"GitHub release lookup failed with HTTP {error.code}") from error
    selected = select(releases, args.channel)
    if selected is None:
        if args.tag is None:
            print("null")
            return
        raise SystemExit(f"No published DeepSeek Harness release for {args.channel}")
    tag = selected["tag_name"]
    info = {"tag": tag, "version": tag.removeprefix("dsh-v"), "commit": commit(tag), "channel": args.channel}
    if output := os.environ.get("GITHUB_OUTPUT"):
        with Path(output).open("a", encoding="utf-8") as file:
            for key, value in info.items():
                file.write(f"{key}={value}\n")
    print(json.dumps(info, indent=2))


if __name__ == "__main__":
    main()
