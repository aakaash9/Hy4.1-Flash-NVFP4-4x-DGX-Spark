#!/usr/bin/env bash
# Local, ring-only NCCL build. Leave the system library alone.
set -euo pipefail
cd "$(dirname "$0")"
version=73cf112295c33aee2b895f329f592f2a9b4b0f97
src=$PWD/.build/nccl
if [[ ! -d $src/.git ]]; then git init -q "$src"; fi
if ! git -C "$src" cat-file -e "$version^{commit}" 2>/dev/null; then
  git -C "$src" fetch --depth=1 --no-tags https://github.com/NVIDIA/nccl.git "$version"
fi
if ! git -C "$src" rev-parse --verify HEAD >/dev/null 2>&1; then
  git -C "$src" checkout --detach "$version"
fi
[[ $(git -C "$src" rev-parse HEAD) == "$version" ]]
# Only the two non-ring connection paths are skipped. The launcher forces NCCL_ALGO=Ring.
python3 - "$src" <<'PY'
from pathlib import Path
import subprocess, sys

root = Path(sys.argv[1])
path = 'src/transport/generic.cc'
clean = subprocess.check_output(['git', 'show', 'HEAD:' + path], cwd=root, text=True)
patched = clean
for kind in ('Tree', 'Pat'):
    signature = 'ncclResult_t ncclTransport' + kind + 'Connect(struct ncclComm* comm) {'
    if patched.count(signature) != 1:
        sys.exit('Unexpected NCCL connection code')
    patched = patched.replace(signature, signature + """
  // Local modification for a four-node switchless ring.
  if (getenv("NCCL_SKIP_TREE_CONNECT")) return ncclSuccess;""")
current = (root / path).read_text()
if current == clean:
    (root / path).write_text(patched)
elif current != patched:
    sys.exit('Unexpected local NCCL changes')
PY
echo "Prepared ring NCCL at $version"
[[ ${1:-} == --source-only ]] && exit 0
make -C "$src" -j"${JOBS:-10}" src.lib CUDA_HOME=/usr/local/cuda \
  NVCC_GENCODE='-gencode=arch=compute_121,code=sm_121'
install -m 755 "$src/build/lib/libnccl.so.2" .build/new-nccl
mv .build/new-nccl libnccl.so.2
