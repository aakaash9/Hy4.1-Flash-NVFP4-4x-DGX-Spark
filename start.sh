#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
source harness/cluster.sh
[[ $# == 0 ]] || { echo 'Use ./start.sh, ./status.sh or ./stop.sh' >&2; exit 2; }
context=${CONTEXT:-1048576}
slots=${PARALLEL:-32}
[[ $context =~ ^[1-9][0-9]{0,6}$ ]] && (( context <= 1048576 )) || { echo "CONTEXT must be 1..1048576"; exit 2; }
[[ $slots =~ ^[1-9][0-9]?$ ]] && (( slots <= 32 )) || { echo "PARALLEL must be 1..32"; exit 2; }
exec 8>cluster.lock
flock -n 8 || { echo "Another operation is in progress"; exit 4; }
source harness/api.sh
ensure_api_key
[[ -f bundle.sha256 ]] || { echo "Run ./prepare.sh first"; exit 1; }
bundle=$(sha256sum bundle.sha256 | cut -d' ' -f1)
all check "$bundle" || { echo "Preflight failed. Check ./status.sh"; exit 1; }
cleanup(){
  trap - EXIT INT TERM
  if all down;then storage_down || echo 'Use ./stop.sh to retry NFS cleanup' >&2;fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM
storage_up || { echo 'NFS setup failed' >&2;exit 1; }
echo "Starting Hy4.1 TP4, context $context, up to $slots streams sharing the KV pool"
if ! all up "$context" "$slots"; then
 echo "Launch failed, stopping this recipe's ranks." >&2
 exit 1
fi
sleep 3
if ! all active; then echo 'A rank exited. Check serve.log on each Spark.' >&2; exit 1; fi
trap - EXIT INT TERM
if ! all status; then echo 'Check ./status.sh for progress'; fi
echo "Loading on Spark One. Check ./status.sh for readiness. Client URL $api_url/v1."
