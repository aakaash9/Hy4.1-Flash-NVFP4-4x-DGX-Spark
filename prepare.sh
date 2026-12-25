#!/usr/bin/env bash
# Run once from Spark 1, and again after updating the checkout or ring settings.
set -euo pipefail
cd "$(dirname "$0")"
source harness/cluster.sh
if [[ ${1:-} == --check-config ]]; then echo 'Configuration syntax OK'; exit 0; fi
[[ $# == 0 ]] || { echo 'Use ./prepare.sh [--check-config]' >&2; exit 2; }
exec 8>cluster.lock
flock -n 8 || { echo 'Another operation is in progress' >&2; exit 4; }
# Only provision our own directory on each worker. Never take over an existing directory.
for r in 0 1 2 3; do
  preflight='set -eu
    test "$(uname -sm)" = "Linux aarch64"
    test "$(systemctl --user show hy41-tp4-rank.service -p ActiveState --value)" = inactive
    docker info --format "{{.ServerVersion}}" >/dev/null
    python3 -c "import sys; sys.exit(sys.version_info < (3,11))"'
  if (( r == 0 )); then
    bash -c "$preflight"
  else
    ssh -n "${ssh_opts[@]}" "${nodes[r]}" "$preflight
      umask 077
      if [ ! -e ~/$worker ]; then
        mkdir -p ~/llm && mkdir ~/$worker && touch ~/$worker/.hy41-worker
      fi
      test -f ~/$worker/.hy41-worker" || { echo "Check prerequisites and $worker on ${nodes[r]}"; exit 1; }
  fi
done
echo 'Checking all checkpoint files on Spark 4. The first full read may take several minutes.'
echo '991e7341d74c291e7f7b33750ba1b33c87f3b1f68ef54ea973e7ad77df80ed7f  harness/manifest.json' | sha256sum -c -
tar -cf - harness/verify.py harness/manifest.json | ssh "${ssh_opts[@]}" "${nodes[3]}" \
  "cd ~/$worker && tar -xf - && python3 -IB harness/verify.py hash"
./build.sh
if [[ ! -e rank.key && ! -L rank.key ]]; then
  (set -C; python3 -c 'import secrets; print(secrets.token_hex(32))' >rank.key)
fi
[[ ! -L rank.key && $(stat -c '%u:%a' rank.key) == "$(id -u):600" ]]
grep -Eq '^[a-f0-9]{64}$' rank.key
files=(tensorfold-native cluster.env rank.key harness/*.sh harness/*.py harness/ganesha.conf harness/Dockerfile harness/manifest.json)
if [[ $nccl_lib == "$PWD/libnccl.so.2" ]]; then
  ./build-nccl.sh
  files+=(libnccl.so.2)
fi
sha256sum "${files[@]}" >bundle.sha256
for r in 1 2 3; do
  echo "Installing worker on ${nodes[r]}"
  tar -cf - "${files[@]}" bundle.sha256 | ssh "${ssh_opts[@]}" "${nodes[r]}" \
    "umask 077 && cd ~/$worker && tar -xf - && sha256sum --quiet -c bundle.sha256"
done
all images
all check "$(sha256sum bundle.sha256 | cut -d' ' -f1)"
echo 'Ready to launch with ./start.sh'
