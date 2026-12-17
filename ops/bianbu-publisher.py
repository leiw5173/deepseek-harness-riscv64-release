"""Submit only the verified bundle from this repository's GitHub preparation job."""

import base64
from datetime import datetime, timezone
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
from urllib.error import HTTPError
from urllib.request import HTTPRedirectHandler, Request, build_opener, urlopen
from zipfile import ZipFile


REPO = "leiw5173/deepseek-harness-riscv64-release"
REPO_ID = 1486923197
WORKFLOW_ID = 444175090
STATE = Path("/var/lib/dsh-bianbu-publisher")
SUBMIT = Path(__file__).resolve().parents[1] / "scripts/submit-community-upload.sh"
RECEIPT = "bianbu-community-submission.json"
CHANGES = re.compile(r"deepseek-harness_(\d+\.\d+\.\d+(?:~(?:beta|rc)\.\d+)?)-([1-9]\d*)_riscv64\.changes")


def command(args, env, **kwargs):
    return subprocess.run(args, env=env, stdout=sys.stderr, check=True, **kwargs)


def api(path, env):
    output = subprocess.check_output(["gh", "api", f"repos/{REPO}/{path}"], env=env, timeout=40)
    return json.loads(output)


def prepared_bundle(request, env):
    run_id, attempt, mode = request["run"], request["attempt"], request["mode"]
    if type(run_id) is not int or run_id <= 0 or type(attempt) is not int or attempt <= 0:
        raise ValueError("Invalid GitHub run or attempt.")
    event = {"check": "workflow_dispatch", "upload": "schedule"}[mode]
    run = api(f"actions/runs/{run_id}", env)
    if (run["workflow_id"], run["head_repository"]["id"], run["head_branch"],
            run["event"], run["run_attempt"]) != (WORKFLOW_ID, REPO_ID, "main", event, attempt):
        raise ValueError("Run does not match the authorized Bianbu workflow and event.")
    jobs = api(f"actions/runs/{run_id}/attempts/{attempt}/jobs", env)["jobs"]
    if not any(job["name"] == "prepare" and job["conclusion"] == "success" for job in jobs):
        raise ValueError("The preparation job did not pass.")
    return f"bianbu-community-upload-{attempt}"


def sha256(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def checksum_records(changes):
    text = changes.read_text(encoding="utf-8")
    block = re.search(r"(?m)^Checksums-Sha256:\n((?:[ \t][^\n]+\n)+)", text)
    if not block:
        raise ValueError("Missing SHA256 records in the changes file.")
    return [line.split() for line in block[1].splitlines()]


class ArtifactReader:
    """Let ZipFile read just the required byte ranges of a GitHub artifact."""

    def __init__(self, url, size):
        self.url = url
        self.size = size
        self.position = 0

    def seekable(self):
        return True

    def tell(self):
        return self.position

    def seek(self, offset, whence=0):
        start = (0, self.position, self.size)[whence]
        if start + offset < 0:
            raise ValueError("Invalid archive offset.")
        self.position = start + offset
        return self.position

    def read(self, size=-1):
        start = self.position
        stop = self.size if size < 0 else min(start + size, self.size)
        if start >= stop:
            return b""
        try:
            request = Request(self.url, headers={"Range": f"bytes={start}-{stop - 1}"})
            with urlopen(request, timeout=35) as response:
                expected = f"bytes {start}-{stop - 1}/{self.size}"
                if response.status != 206 or response.headers.get("Content-Range") != expected:
                    raise ValueError("Artifact server returned the wrong byte range.")
                data = response.read(stop - start + 1)
        except OSError:
            raise ValueError("Could not fetch the GitHub artifact byte range.") from None
        if len(data) != stop - start:
            raise ValueError("Truncated GitHub artifact byte range.")
        self.position = stop
        return data


def artifact_url(artifact_id, env):
    class NoRedirect(HTTPRedirectHandler):
        def redirect_request(self, *args, **kwargs):
            return None

    request = Request(f"https://api.github.com/repos/{REPO}/actions/artifacts/{artifact_id}/zip",
                      headers={"Authorization": f"Bearer {env['GH_TOKEN']}"})
    try:
        with build_opener(NoRedirect).open(request, timeout=30):
            raise ValueError("Expected GitHub to redirect the artifact download.")
    except HTTPError as error:
        url = error.headers.get("Location", "")
        if error.code != 302 or not url.startswith("https://"):
            raise ValueError(f"GitHub artifact download returned HTTP {error.code}.") from None
        return url


def download_bundle(run, name, folder, env):
    # Only a local administrator can stage a cache for a specific workflow run.
    cache = STATE / f"cache-{run}"
    if not cache.is_dir():
        command(["gh", "run", "download", str(run), "-R", REPO, "--name", name,
                 "--dir", str(folder)], env, timeout=540)
        return

    artifacts = api(f"actions/runs/{run}/artifacts", env)["artifacts"]
    live = [item for item in artifacts if item["name"] == name and not item["expired"]]
    if len(live) != 1:
        raise ValueError("Expected exactly one live upload artifact for this attempt.")
    artifact = live[0]
    reader = ArtifactReader(artifact_url(artifact["id"], env), artifact["size_in_bytes"])
    with ZipFile(reader) as archive:
        members = archive.namelist()
        changes = [member for member in members if CHANGES.fullmatch(member)]
        if len(changes) != 1 or any(not re.fullmatch(r"deepseek-harness_[a-zA-Z0-9.~_-]+", member)
                                     for member in members):
            raise ValueError("Unexpected filenames in the GitHub artifact.")
        changes_path = folder / changes[0]
        changes_path.write_bytes(archive.read(changes[0]))
        checksums = {file: digest for digest, _, file in checksum_records(changes_path)}
        for member in members:
            if member == changes[0]:
                continue
            saved = cache / member
            if saved.is_file() and not saved.is_symlink() and sha256(saved) == checksums.get(member):
                shutil.copyfile(saved, folder / member)
                print(f"Reused a digest-matched local copy of {member}", file=sys.stderr)
            else:
                with archive.open(member) as source, (folder / member).open("xb") as destination:
                    shutil.copyfileobj(source, destination, 1024 * 1024)


def verify_files(folder, changes, version, revision):
    prefix = f"deepseek-harness_{version}"
    name = f"{prefix}-{revision}"
    filenames = {
        f"{prefix}.orig.tar.gz", f"{name}.debian.tar.xz", f"{name}.dsc",
        f"{name}_riscv64.deb",
    }
    optional = f"{prefix}.orig-vipssources.tar.gz"
    if f"Version: {version}-{revision}" not in changes.read_text(encoding="utf-8").splitlines():
        raise ValueError("Wrong version in the changes file.")
    found = set()
    for digest, size, filename in checksum_records(changes):
        if filename in found or filename not in filenames | {optional}:
            raise ValueError(f"Unexpected file in changes: {filename}")
        path = folder / filename
        if path.is_symlink() or not path.is_file() or path.stat().st_size != int(size) or sha256(path) != digest:
            raise ValueError(f"Invalid checksum, size, or type: {filename}")
        found.add(filename)
    if not filenames <= found or {path.name for path in folder.iterdir()} != found | {changes.name}:
        raise ValueError("The bundle does not contain exactly the expected Debian files.")
    return folder / f"{name}_riscv64.deb"


def atomic_json(path, value):
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, encoding="utf-8", delete=False) as stream:
        temporary = Path(stream.name)
        json.dump(value, stream)
        stream.flush()
        os.fsync(stream.fileno())
    temporary.replace(path)
    directory = os.open(path.parent, os.O_DIRECTORY)
    try:
        os.fsync(directory)
    finally:
        os.close(directory)


def signed_receipt(data, folder):
    payload = json.dumps(data, separators=(",", ":")).encode()
    signature = folder / "receipt.sig"
    command(["gpg", "--batch", "--local-user", os.environ["BIANBU_UPLOAD_FINGERPRINT"],
             "--output", str(signature), "--detach-sign"], os.environ, input=payload, timeout=30)
    return {"result": "receipt", "receipt": payload.decode(), "signature": base64.b64encode(signature.read_bytes()).decode()}


def publish(request, env):
    mode = request["mode"]
    if mode == "upload" and not (STATE / "enabled").is_file():
        raise ValueError("Live Bianbu submission has not been enabled locally.")
    artifact = prepared_bundle(request, env)
    with tempfile.TemporaryDirectory(dir=STATE) as temp:
        folder = Path(temp)
        download_bundle(request["run"], artifact, folder, env)
        entries = list(folder.glob("*.changes"))
        match = CHANGES.fullmatch(entries[0].name) if len(entries) == 1 else None
        if not match or entries[0].is_symlink() or not entries[0].is_file():
            raise ValueError("Expected exactly one non-Alpha DeepSeek Harness changes file.")
        changes = entries[0]
        version, revision = match.groups()
        deb = verify_files(folder, changes, version, revision)
        digest = "sha256:" + sha256(deb)
        release = f"dsh-v{version.replace('~', '-')}-bianbu.{revision}"
        info = api(f"releases/tags/{release}", env)
        if info["draft"] or info["author"]["login"] != "github-actions[bot]":
            raise ValueError("The bundle has no verified GitHub Actions release.")
        assets = {asset["name"]: asset for asset in info["assets"] if asset["state"] == "uploaded"}
        if assets.get(deb.name.replace("~", "."), {}).get("digest") != digest:
            raise ValueError("The bundle binary differs from the verified GitHub release.")
        remote_receipt = RECEIPT in assets
        receipt = STATE / f"{release}.json"
        pending = STATE / f"{release}.pending"
        if mode == "upload":
            if remote_receipt:
                return {"result": "already-submitted", "release": release}
            if receipt.is_file():
                data = json.loads(receipt.read_text(encoding="utf-8"))
                if data["binary_digest"] != digest:
                    raise ValueError("Saved submission digest differs from the current release.")
                return signed_receipt(data, folder)
            if pending.exists():
                raise ValueError(f"Submission state is uncertain for {release}. Check Bianbu before retrying.")

        signing_env = dict(os.environ)
        command(["bash", str(SUBMIT), str(changes), "check"], signing_env, timeout=180)
        if mode == "check":
            return {"result": "verified", "release": release, "duplicate_guard": remote_receipt or receipt.is_file()}

        atomic_json(pending, {"release": release, "actions_run": request["run"], "binary_digest": digest})
        command(["bash", str(SUBMIT), str(changes), "upload"], signing_env, timeout=420)
        data = {
            "release": release, "actions_run": request["run"], "suite": "experimental",
            "binary_digest": digest, "ftp_submitted_at": datetime.now(timezone.utc).isoformat(),
        }
        atomic_json(receipt, data)
        pending.unlink()
        return signed_receipt(data, folder)


def main():
    request = json.loads(sys.stdin.buffer.readline(16384))
    token = request.pop("token")
    if not isinstance(token, str) or not re.fullmatch(r"[A-Za-z0-9._~+/-]{20,8192}=*", token):
        raise ValueError("Expected a GitHub Actions job token.")
    env = dict(os.environ, GH_TOKEN=token, GH_PROMPT_DISABLED="1")
    with (STATE / "publisher.lock").open("a", encoding="utf-8") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        print(json.dumps(publish(request, env), separators=(",", ":")))


if __name__ == "__main__":
    main()
