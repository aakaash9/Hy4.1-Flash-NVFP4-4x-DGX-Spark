#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
source harness/settings.sh
rank=$1
case "$rank" in [0-3]) ;; *) exit 2;; esac
if [[ $rank != 3 && -z ${HY41_VIEW:-} ]];then
    exec python3 -IB harness/view.py serve "$@"
fi
exec 9>rank.lock
flock -n 9 || exit 3
export TF_RANK_SECRET_FILE="$PWD/rank.key" TF_COMM_BACKEND=roce TF_TP_ROCE_RELAY=1 TF_CUDA_PEER_RING=1
export LD_LIBRARY_PATH="${TF_NCCL_LIB%/*}:/usr/local/cuda/lib64:${LD_LIBRARY_PATH:-}"
export NCCL_SOCKET_IFNAME=$management_if NCCL_IB_HCA="$hca0,$hca1" NCCL_IB_GID_INDEX=$gid NCCL_IB_DISABLE=0 NCCL_IB_ROCE_VERSION_NUM=2 \
  NCCL_NET=IB NCCL_NET_PLUGIN=none NCCL_NVLS_ENABLE=0 NCCL_CUMEM_ENABLE=0 NCCL_CROSS_NIC=1 NCCL_IGNORE_CPU_AFFINITY=1 NCCL_SKIP_TREE_CONNECT=1 \
  NCCL_ALGO=Ring NCCL_PROTO=Simple NCCL_P2P_LEVEL=SYS NCCL_MIN_NCHANNELS=2 NCCL_MAX_NCHANNELS=2 \
  NCCL_IB_SUBNET_PREFIX_LEN=24 NCCL_IB_SUBNET_AWARE_ROUTING=1 NCCL_DEBUG=WARN
unset NCCL_IB_MERGE_NICS
test -r "$TF_NCCL_LIB"

cg=/sys/fs/cgroup$(cut -d: -f3 /proc/self/cgroup)
test "$(cat "$cg/memory.swap.max")" = 0
export TF_TP_ROCE_HCA="$hca0:$gid,$hca1:$gid" TF_TP_ROCE_FAST=1
export TF_TP_MAILBOX_TIMEOUT_S=3600 TF_TP_MAILBOX_MAX_KB=1024
export TF_HY4_ENGRAM_MODE=resident
export HF_HUB_OFFLINE=1 TENSORFOLD_NO_UPDATE_CHECK=1
name=RadixArk/Hy4.1-flash-NVFP4
if [[ $rank == 3 ]]; then
  repo="$HOME/.cache/huggingface/hub/models--RadixArk--Hy4.1-flash-NVFP4"
else
  repo=$HY41_VIEW
  [[ $repo =~ ^/proc/self/fd/[0-9]+$ ]]
  test "$(stat -fc %T "$repo")" = nfs
fi
path="$repo/snapshots/1e84bce5843fd80cb48d9bc0c8cfe9bc1b543be9"
test -r "$path/config.json"
TENSORFOLD_CHECKPOINT_SHA256=$(sha256sum harness/manifest.json | cut -d' ' -f1)
export TENSORFOLD_CHECKPOINT_SHA256
context=$2
slots=$3
listener=(--host 127.0.0.1 --port 8888)
if [[ $rank == 0 ]]; then
    source harness/api.sh
    api_key >/dev/null
    listener=(--host 0.0.0.0 --port 8888 --require-api-key --api-key-file "$api_file")
fi
echo $$ > rank.pid
echo "serve $(hostname) rank $rank/4"
exec ./tensorfold-native serve "$path" --name "$name" --precision full --tp 4 --rank "$rank" --master "$master" --master-port 29550 --context "$context" --parallel "$slots" "${listener[@]}" --spill-gib 0
