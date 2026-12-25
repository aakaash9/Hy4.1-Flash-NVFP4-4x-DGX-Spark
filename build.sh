#!/usr/bin/env bash
# Assemble the same server + Hy4.1 source tree used on the reference cluster.
set -euo pipefail
cd "$(dirname "$0")"
server=f0845cb0fccc2133661d7e343f176f14b081a1e9
base=9d6481f8eb406efef073ec85ccbd3f3829db7cbf
adapter=9c2b80c2c1ad71be7a79b59b122cf73df44c746e
tree=4c5e93b29120309af6b9e30737f5f7f44b9b834a
src=$PWD/.build/TensorFold
if [[ ! -d $src/.git ]]; then git init -q "$src"; fi
(
  cd "$src"
  if ! git cat-file -e "$server^{commit}" 2>/dev/null || ! git cat-file -e "$adapter^{commit}" 2>/dev/null || ! git cat-file -e "$base^{commit}" 2>/dev/null; then
    git fetch --no-tags --depth=1 https://github.com/ashhart/TensorFold.git "$server" "$base" "$adapter"
  fi
  if ! git rev-parse --verify HEAD >/dev/null 2>&1; then git checkout --detach "$server"; fi
  [[ $(git rev-parse HEAD) == "$server" ]]
  if git diff --cached --quiet; then
    git diff --binary "$base" "$adapter" | git apply --index
  fi
  [[ $(git write-tree) == "$tree" ]] && git diff --quiet && [[ -z $(git ls-files -o --exclude-standard) ]] || {
    echo 'Unexpected TensorFold changes. Inspect .build/TensorFold before retrying.' >&2; exit 1;
  }
  echo "Verified TensorFold source tree $tree"
)
[[ ${1:-} == --source-only ]] && exit 0
[[ $(uname -sm) == 'Linux aarch64' ]] || { echo 'Build on Spark 1.' >&2; exit 1; }
nvcc=${NVCC:-/usr/local/cuda/bin/nvcc}
[[ -x $nvcc ]] || { echo "Missing CUDA compiler at $nvcc" >&2; exit 1; }
cuda_dir=$(dirname "$nvcc")
export PATH="$cuda_dir:$PWD/.build/zig:$PATH"
if [[ $(zig version 2>/dev/null || true) != 0.17.0 ]]; then
  curl -fsSL --retry 3 https://ziglang.org/download/0.17.0/zig-aarch64-linux-0.17.0.tar.xz -o .build/zig.tar.xz
  echo '9e8d11661d4ae3bd57702a3832781e23ad151dde5798e16a5ccd503f65234ff8  .build/zig.tar.xz' | sha256sum -c -
  mkdir -p .build/zig
  tar -xJf .build/zig.tar.xz -C .build/zig --strip-components=1
  hash -r
fi
[[ $(zig version) == 0.17.0 ]]
# -Dgpu selects the single-GPU product build. Its default install step builds the server.
(cd "$src" && zig build -Dgpu=spark -Dnvcc="$nvcc" -j"${JOBS:-10}")
install -m 755 "$src/zig-out/native/bin/tensorfold-native" .build/new-engine
mv .build/new-engine tensorfold-native
