"""Read only the specified Spark Four HF snapshot. Never fetch, move or repair weights."""

import hashlib
import json
import sys
from pathlib import Path

REV = "1e84bce5843fd80cb48d9bc0c8cfe9bc1b543be9"
repo = Path.home() / ".cache/huggingface/hub/models--RadixArk--Hy4.1-flash-NVFP4"
manifest = Path(__file__).with_name("manifest.json")
files = json.loads(manifest.read_bytes())


def ready():
    root = repo / "snapshots" / REV
    pending = []
    for name, (size, digest) in files.items():
        p = root / name
        if not p.is_file() or p.stat().st_size != size:
            pending.append(name)
            continue
        if (
            name.endswith(".safetensors")
            and p.resolve() != (repo / "blobs" / digest).resolve()
        ):
            raise ValueError("Wrong cached blob for " + name)
    if pending:
        print(
            "Pending",
            sum(x.endswith(".safetensors") for x in pending),
            "of 28 shards;",
            len(pending),
            "files total",
            flush=True,
        )
        return False
    return True


def verify():
    root = repo / "snapshots" / REV
    for name, (size, digest) in files.items():
        with (root / name).open("rb") as f:
            if hashlib.file_digest(f, "sha256").hexdigest() != digest:
                raise ValueError("SHA-256 mismatch for " + name)
    print(hashlib.sha256(manifest.read_bytes()).hexdigest())


if __name__ == "__main__":
    if not ready():
        sys.exit(3)
    if sys.argv[1:] == ["hash"]:
        verify()
    else:
        print("Ready")
