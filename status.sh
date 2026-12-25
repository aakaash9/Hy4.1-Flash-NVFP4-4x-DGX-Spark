#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
source harness/cluster.sh
source harness/api.sh
all status | sort
if docker inspect --type container -f '{{.State.Running}}' hy41-tp4-reader 2>/dev/null | grep -x true >/dev/null;then
  echo "Weights over read-only NFS 4.0 from Spark Four. Run ./stop.sh after serving to release all views."
fi
if ! systemctl --user is-active --quiet "$unit";then
  echo 'Head is stopped. The most recent rank log is serve.log on each Spark.'
  exit 0
fi
sed -n '2p' serve.log
if api_get v1/models | python3 -c 'import json,sys
try:
 d=json.load(sys.stdin)["data"][0]
 if d["id"]!="RadixArk/Hy4.1-flash-NVFP4":sys.exit(1)
 print("Ready",d["id"],"at",sys.argv[1]+"/v1")
except Exception:sys.exit(1)' "$api_url"; then
  grep -m1 'info: hy4 kv pages:' serve.log || true
  api_get metrics | awk '
    /^tensorfold:requests_running / {r=$2}
    /^tensorfold:requests_waiting / {w=$2}
    /^tensorfold:kv_pool_capacity_tokens\{pool="main"\}/ {c=$2}
    /^tensorfold:kv_pool_available_tokens\{pool="main"\}/ {a=$2}
    END {if (length(r)) printf "Requests running %s, waiting %s\n",r,w; if(c) printf "Shared KV free %s of %s tokens\n",a,c}' || true
else
  echo 'API not ready. Latest message on Spark One:'
  tail -1 serve.log
fi
