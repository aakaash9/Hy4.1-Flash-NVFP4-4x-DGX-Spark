#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
source harness/cluster.sh
exec 8>cluster.lock
if ! flock -n 8; then echo 'Another operation is in progress.' >&2;exit 4;fi
all down
storage_down
