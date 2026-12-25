"""Give the native rank a kernel NFS directory handle, leaving GPU and memory policy on the host."""

import os
import pathlib
import socket
import subprocess
import sys
import tempfile

sender = """
import os,socket,sys
assert any(x.split()[1]=='/weights' and x.split()[2]=='nfs4' and 'ro' in x.split()[3].split(',') for x in open('/proc/mounts'))
with socket.socket(socket.AF_UNIX) as s:
    s.connect('/socket/'+sys.argv[1])
    socket.send_fds(s,[b'R'],[os.open('/weights',os.O_RDONLY|os.O_DIRECTORY)])
"""
with (
    tempfile.TemporaryDirectory(dir="sharing/socket") as tmp,
    socket.socket(socket.AF_UNIX) as sock,
):
    sock.bind(tmp + "/fd")
    sock.listen(1)
    sock.settimeout(10)
    subprocess.run(
        [
            "docker",
            "exec",
            "--user",
            f"{os.getuid()}:{os.getgid()}",
            "hy41-tp4-reader",
            "/usr/bin/python3",
            "-IB",
            "-c",
            sender,
            os.path.basename(tmp) + "/fd",
        ],
        check=True,
        timeout=20,
    )
    conn, _ = sock.accept()
    with conn:
        msg, fds, _, _ = socket.recv_fds(conn, 1, 1)
        assert msg == b"R" and len(fds) == 1
        fd = fds[0]
os.set_inheritable(fd, True)
assert os.fstatvfs(fd).f_flag & os.ST_RDONLY
repo = "/proc/self/fd/" + str(fd)
if sys.argv[1] == "check":
    root = pathlib.Path(repo) / "snapshots/1e84bce5843fd80cb48d9bc0c8cfe9bc1b543be9"
    assert (root / "config.json").stat().st_size > 0
    assert len(list(root.glob("*.safetensors"))) == 28
    with (root / "model-00001-of-00028.safetensors").open("rb") as f:
        assert len(f.read(16)) == 16
    print(socket.gethostname(), "read-only NFS ready")
else:
    assert sys.argv[1] == "serve"
    os.environ["HY41_VIEW"] = repo
    os.execv("/bin/bash", ["bash", "harness/rank.sh", *sys.argv[2:]])
