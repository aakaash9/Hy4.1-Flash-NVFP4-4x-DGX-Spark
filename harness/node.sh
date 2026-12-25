#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
source harness/settings.sh
action=$1 rank=$2
[[ $rank =~ ^[0123]$ ]]
state(){ systemctl --user show "$unit" --property=ActiveState --value 2>/dev/null || echo unknown; }
check(){
  [[ $(state) == inactive ]] || { echo "rank $rank already active or unavailable"; exit 1; }
  flock -n rank.lock true || { echo "rank $rank in use"; exit 1; }
  busy=$(nvidia-smi --query-compute-apps=pid --format=csv,noheader)
  [[ -z $busy ]] || { echo "rank $rank GPU in use"; exit 1; }
  sockets=$(ss -ltnH '( sport = :8888 or sport = :29550 or sport = :29557 )')
  [[ -z $sockets ]] || { echo "rank $rank ports busy"; exit 1; }
  test -r "$TF_NCCL_LIB" || { echo "rank $rank cannot read $TF_NCCL_LIB"; exit 1; }
  test -x tensorfold-native
  [[ $(stat -c '%u:%a' rank.key) == "$(id -u):600" ]]
  sha256sum --quiet -c bundle.sha256 || { echo "Run ./prepare.sh again"; exit 1; }
  [[ $(sha256sum bundle.sha256 | cut -d' ' -f1) == "$1" ]] || { echo "rank $rank has a different bundle"; exit 1; }
  ip link show "$management_if" >/dev/null
  for hca in "$hca0" "$hca1"; do
    [[ $(cat "/sys/class/infiniband/$hca/ports/1/gid_attrs/types/$gid") == 'RoCE v2' ]] || {
      echo "rank $rank needs RoCE v2 on $hca GID $gid"; exit 1;
    }
  done
  case $rank in
    0) ips=("$master" "$one_to_four");;
    1) ips=("$two_to_three");;
    2) ips=("$three_to_two" "$three_to_four" "$three_to_four_b");;
    3) ips=("$four_to_one" "$four_to_three" "$four_to_three_b");;
  esac
  for addr in "${ips[@]}"; do
    ip -o -4 addr show | awk '{print $4}' | cut -d/ -f1 | grep -Fx "$addr" >/dev/null || {
      echo "rank $rank missing local address $addr"; exit 1;
    }
  done
  bash harness/nfs.sh check "$rank"
}
case "$action" in
images)
  target=reader
  if (( rank == 3 )); then target=server; fi
  docker build --target "$target" -t "hy41-tp4-$target:local" - <harness/Dockerfile
  ;;
nfs-*) bash harness/nfs.sh "${action#nfs-}" "$rank";;
check) check "$3";;
active) systemctl --user is-active --quiet "$unit";;
up)
  [[ $(state) == inactive ]]
  systemd-run --user --quiet --collect --unit="$unit" --description="TensorFold Hy4.1 rank $rank" \
    --property=MemorySwapMax=0 --property=KillMode=mixed --property=TimeoutStopSec=75s \
    --working-directory="$PWD" /bin/bash "$PWD/harness/node.sh" run "$rank" "$3" "$4"
  ;;
run)
  exec >serve.log 2>&1
  date -u
  echo "rank=$rank context=$3 slots=$4"
  cg=/sys/fs/cgroup$(cut -d: -f3 /proc/self/cgroup)
  [[ $(cat "$cg/memory.swap.max") == 0 ]]
  pid=''
  finish(){
    trap - EXIT TERM INT
    if [[ -n $pid ]] && kill -0 "$pid" 2>/dev/null; then
      kill -TERM "$pid" 2>/dev/null || true
      for _ in {1..120};do kill -0 "$pid" 2>/dev/null || break; sleep 0.25;done
      if kill -0 "$pid" 2>/dev/null && [[ $(readlink "/proc/$pid/exe" || true) == "$PWD/tensorfold-native" ]]; then kill -KILL "$pid" || true; fi
      wait "$pid" || true
    fi
    if [[ -n $pid && $(cat rank.pid 2>/dev/null || true) == "$pid" ]];then unlink rank.pid;fi
  }
  trap finish EXIT
  trap 'exit 0' TERM INT
  bash harness/rank.sh "$rank" "$3" "$4" &
  pid=$!
  wait "$pid"
  ;;
down)
  if [[ $(state) != inactive ]]; then
    [[ $(systemctl --user show "$unit" -p Description --value) == "TensorFold Hy4.1 rank $rank" ]]
    systemctl --user stop "$unit"
  fi
  echo "rank $rank stopped"
  ;;
status)
  st=$(state)
  if [[ $st == active ]];then
    cg=/sys/fs/cgroup$(systemctl --user show "$unit" -p ControlGroup --value)
    p=$(cat rank.pid 2>/dev/null || true)
    if [[ -n $p && -f /proc/$p/status && $(readlink "/proc/$p/exe" || true) == "$PWD/tensorfold-native" ]];then
      printf 'rank %s  active  pid %s  swap %s B (limit %s)  available %s GiB\n' "$rank" "$p" "$(cat "$cg/memory.swap.current")" "$(cat "$cg/memory.swap.max")" "$(awk '/MemAvailable:/{printf "%.1f",$2/1048576}' /proc/meminfo)"
    else echo "rank $rank starting";fi
  else
    echo "rank $rank $st"
  fi
  ;;
*) exit 2;;
esac
