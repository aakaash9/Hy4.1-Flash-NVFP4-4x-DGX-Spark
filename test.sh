#!/usr/bin/env bash
# Offline controller tests. No cluster, Docker daemon or model required.
set -euo pipefail
cd "$(dirname "$0")"
for f in *.sh harness/*.sh; do bash -n "$f"; done
python3 - <<'PY'
from pathlib import Path
import hashlib, json
for path in Path('harness').glob('*.py'):
    compile(path.read_bytes(), str(path), 'exec')
manifest = Path('harness/manifest.json').read_bytes()
assert hashlib.sha256(manifest).hexdigest() == '991e7341d74c291e7f7b33750ba1b33c87f3b1f68ef54ea973e7ad77df80ed7f'
assert sum(f.endswith('.safetensors') for f in json.loads(manifest)) == 28
PY
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp -R harness *.sh "$tmp/"
sed 's/192\.0\.2\.11/192.168.50.11/g;s/10\.42\./10.78./g' cluster.env.example >"$tmp/config"
cp cluster.env.example "$tmp/cluster.env"
cd "$tmp"
reject(){
  if "$@" >test.log 2>&1; then echo "Unexpected success: $*"; exit 1; fi
}
reject ./prepare.sh --check-config
grep -q 'Replace the example' test.log
cp config cluster.env
./prepare.sh --check-config
echo 'master=$one_to_four' >>cluster.env
reject ./prepare.sh --check-config
cp config cluster.env

# Replace only the node boundary and Linux utilities in the disposable copy.
cat >>harness/cluster.sh <<'MOCK'
node(){
  echo "$*" >>events
  [[ "$1 $2" != "${FAIL_AT:-}" ]]
}
flock(){ return 0; }
sleep(){ return 0; }
sha256sum(){ echo 'hash  bundle.sha256'; }
stat(){ echo "$(id -u):600"; }
docker(){ echo true; }
systemctl(){ return 0; }
curl(){
  grep -qx 'Authorization: Bearer dummy' || return 1
  case "${!#}" in
    http://192.168.50.11:8888/v1/models) echo '{"data":[{"id":"RadixArk/Hy4.1-flash-NVFP4"}]}';;
    http://192.168.50.11:8888/metrics) echo 'tensorfold:requests_running 2';;
    *) return 1;;
  esac
}
MOCK
touch bundle.sha256 serve.log
reject env CONTEXT=1048577 ./start.sh
reject env PARALLEL=33 ./start.sh
[[ ! -e events ]]
reject env FAIL_AT='2 check' ./start.sh
[[ $(wc -l <events) -eq 4 ]]
: >events
reject env FAIL_AT='1 nfs-mount' ./start.sh
if grep -q ' up ' events; then exit 1; fi
[[ $(tail -1 events) == '3 nfs-unexport' ]]
: >events
reject env FAIL_AT='3 up' ./start.sh
[[ $(grep -c ' down$' events) == 4 ]]
: >events
./start.sh
[[ $(grep -c ' up 1048576 32$' events) == 4 ]]
[[ $(cat api.keys) == 'hy41[inference,read]: dummy' ]]
./status.sh >status
grep -q 'Ready RadixArk/Hy4.1-flash-NVFP4' status
grep -q 'Requests running 2' status
./stop.sh
python3 - <<'PY'
from pathlib import Path
events = [s.split()[1] for s in Path('events').read_text().splitlines()]
assert events == (['check']*4 + ['nfs-export', 'nfs-relay'] + ['nfs-mount']*3 +
                  ['up']*4 + ['active']*4 + ['status']*8 + ['down']*4 +
                  ['nfs-unmount']*3 + ['nfs-unrelay', 'nfs-unexport']), events
PY
echo 'Offline tests passed'
