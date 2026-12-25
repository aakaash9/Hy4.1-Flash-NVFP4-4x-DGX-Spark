#!/usr/bin/env bash
# Sourced from the recipe root by the controller and the user services.
umask 077
[[ -f cluster.env ]] || { echo 'Copy cluster.env.example to cluster.env and configure your ring first.' >&2; exit 2; }
# shellcheck source=cluster.env.example
source ./cluster.env
# Used by the controller and rank scripts.
# shellcheck disable=SC2034
worker=llm/hy41-tp4-worker
# shellcheck disable=SC2034
unit=hy41-tp4-rank.service
export TF_NCCL_LIB="$nccl_lib"
check_config(){
  [[ ${#nodes[@]} == 4 && $gid =~ ^[0-9]+$ && $nccl_lib == /* ]] || return 2
  local host
  for host in "${nodes[@]}"; do
    [[ $host =~ ^[[:alnum:]][[:alnum:]_.-]*$ ]] || { echo "Expected an SSH alias" >&2; return 2; }
  done
  python3 - "$master" "$one_to_four" "$four_to_one" "$three_to_four" "$four_to_three" \
    "$two_to_three" "$three_to_two" "$three_to_four_b" "$four_to_three_b" "${nodes[@]}" <<'PY'
import ipaddress, sys
ips = [ipaddress.IPv4Address(s) for s in sys.argv[1:10]]
if len(set(ips)) != 9 or len(set(sys.argv[10:])) != 4:
    sys.exit('Use distinct interface addresses and four distinct SSH aliases.')
if any(ip.is_unspecified or ip.is_loopback or ip.is_multicast or ip.is_reserved
       or ip in ipaddress.ip_network('192.0.2.0/24') or str(ip) in {
          '10.42.14.1','10.42.14.4','10.42.34.3','10.42.34.4',
          '10.42.23.2','10.42.23.3','10.42.35.3','10.42.35.4'} for ip in ips):
    sys.exit('Replace the example addresses in cluster.env with your actual unicast IPv4 addresses.')
PY
}
