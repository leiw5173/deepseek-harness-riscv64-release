"""Submit only the verified bundle from this repository's GitHub preparation job."""

import base64
from datetime import datetime, timezone
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile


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


def verify_files(folder, changes, version, revision):
    prefix = f"deepseek-harness_{version}"
    name = f"{prefix}-{revision}"
    filenames = {
        f"{prefix}.orig.tar.gz", f"{name}.debian.tar.xz", f"{name}.dsc",
        f"{name}_riscv64.deb",
    }
    optional = f"{prefix}.orig-vipssources.tar.gz"
    text = changes.read_text(encoding="utf-8")
    block = re.search(r"(?m)^Checksums-Sha256:\n((?:[ \t][^\n]+\n)+)", text)
    if not block or f"Version: {version}-{revision}" not in text.splitlines():
        raise ValueError("Missing version or SHA256 records in the changes file.")
    found = set()
    for line in block[1].splitlines():
        digest, size, filename = line.split()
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
        command(["gh", "run", "download", str(request["run"]), "-R", REPO, "--name", artifact,
                 "--dir", temp], env, timeout=540)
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
