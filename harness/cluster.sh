#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
source harness/settings.sh
check_config
ssh_opts=(-o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 -o ServerAliveCountMax=4)
node(){
 local rank=$1 action=$2
 shift 2
 if (( rank == 0 ));then bash harness/node.sh "$action" "$rank" "$@"
 else ssh -n "${ssh_opts[@]}" "${nodes[rank]}" "cd ~/$worker && bash harness/node.sh $action $rank $*"; fi
}
all(){
 local r rc=0 pids=()
 for r in 0 1 2 3; do node "$r" "$@" & pids+=($!);done
 for p in "${pids[@]}";do wait "$p" || rc=1;done
 return "$rc"
}

# The clients must release their NFS volumes before the relay or server stops.
views(){
 local pids=() rc=0 r p
 for r in 0 1 2;do node "$r" "nfs-$1" & pids+=($!);done
 for p in "${pids[@]}";do wait "$p" || rc=1;done
 return "$rc"
}
storage_up(){
 echo 'Opening read-only NFS 4.0 on Spark Four over the ConnectX ring'
 node 3 nfs-export && node 2 nfs-relay && views mount
}
storage_down(){
 views unmount && node 2 nfs-unrelay && node 3 nfs-unexport
}
