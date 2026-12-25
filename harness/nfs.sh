#!/usr/bin/env bash
# A read-only kernel NFS volume for the native TensorFold rank, via a user-owned directory descriptor.
set -euo pipefail
cd "$(dirname "$0")/.."
action=$1
rev=1e84bce5843fd80cb48d9bc0c8cfe9bc1b543be9
repo=$HOME/.cache/huggingface/hub/models--RadixArk--Hy4.1-flash-NVFP4
source harness/settings.sh
rank=$2
srv=hy41-tp4-server:local
client=hy41-tp4-reader:local
tag=hy41-tp4
label=tf.recipe=$tag
vol=hy41-tp4-nfs-data
name=hy41-tp4-reader
relay=hy41-tp4-relay.service
case "$rank" in
 0) addr=$four_to_one;;
 1) addr=$three_to_two;;
 2) addr=$four_to_three;;
 3) name=hy41-tp4-export;addr=;;
 *) exit 2;;
esac
docker info --format '{{.ServerVersion}}' >/dev/null
owned(){ [[ $(docker inspect --type container -f '{{index .Config.Labels "tf.recipe"}}' "$name") == "$tag" ]]; }
remove_container(){
 if docker container inspect "$name" >/dev/null 2>&1;then
   owned || { echo "Refusing to stop unknown $name";exit 1; }
   docker stop -t 5 "$name" >/dev/null
   docker rm "$name" >/dev/null
 fi
}
case "$action" in
 check)
   if docker container inspect "$name" >/dev/null 2>&1;then echo "$name still present, run ./stop.sh";exit 1;fi
   if [[ -z $addr ]];then
     docker image inspect "$srv" >/dev/null
     python3 -B harness/verify.py ready
   else
     docker image inspect "$client" >/dev/null
     if docker volume inspect "$vol" >/dev/null 2>&1;then echo "$vol still present";exit 1;fi
   fi
   if [[ -z $addr || $rank == 2 ]]; then
     [[ -z $(ss -ltnH '( sport = :22049 )') ]] || { echo 'NFS port in use';exit 1; }
   fi
   ;;
 export)
   [[ -z $addr && -r $repo/snapshots/$rev/config.json ]]
   mkdir -p sharing
   sed -e "s/@uid@/$(id -u)/" -e "s/@gid@/$(id -g)/" \
     -e "s/@clients@/$one_to_four, $three_to_four, $three_to_four_b/" \
     harness/ganesha.conf >sharing/ganesha.conf
   docker run -d --pull=never --name "$name" --label "$label" --cap-add DAC_READ_SEARCH --security-opt no-new-privileges \
    -p "$four_to_one:22049:2049/tcp" -p "$four_to_three:22049:2049/tcp" -p "$four_to_three_b:22049:2049/tcp" \
    --mount "type=bind,source=$PWD/sharing/ganesha.conf,target=/etc/ganesha/ganesha.conf,readonly" \
    --mount "type=bind,source=$repo,target=/hy41,readonly" --entrypoint sh "$srv" \
    -ec 'rpcbind; exec /usr/bin/ganesha.nfsd -F -L STDERR -f /etc/ganesha/ganesha.conf' >/dev/null
   sleep 2
   [[ $(docker inspect -f '{{.State.Running}}' "$name") == true ]]
   ;;
 relay)
   [[ $rank == 2 ]]
   systemd-run --user --quiet --collect --unit="$relay" --description="Hy41 NFS fabric relay" /usr/bin/python3 -IB "$PWD/harness/relay.py" \
     "$three_to_two" "$two_to_three" "$three_to_four_b" "$four_to_three_b"
   sleep 0.5
   systemctl --user is-active --quiet "$relay"
   ;;
 mount)
   [[ -n $addr ]]
   mkdir -p sharing/socket
   opts="addr=$addr,port=22049,nfsvers=4.0,proto=tcp,ro,nosuid,nodev,noexec,nconnect=8,rsize=1048576,hard,timeo=600"
   docker volume create --label "$label" --driver local --opt type=nfs --opt "device=:/hy41" --opt "o=$opts" "$vol" >/dev/null
   [[ $(docker volume inspect -f '{{index .Labels "tf.recipe"}} {{index .Options "o"}}' "$vol") == "$tag $opts" ]]
   docker run -d --pull=never --label "$label" --name "$name" --network none --user "$(id -u):$(id -g)" --cap-drop ALL \
    --security-opt no-new-privileges --read-only --mount "type=bind,source=$PWD/sharing/socket,target=/socket,readonly" \
    --mount "type=volume,source=$vol,target=/weights,readonly,volume-nocopy" --entrypoint /bin/sleep "$client" infinity >/dev/null
   python3 -IB harness/view.py check
   ;;
 unmount)
   [[ -n $addr ]]
   remove_container
   if docker volume inspect "$vol" >/dev/null 2>&1;then
     [[ $(docker volume inspect -f '{{index .Labels "tf.recipe"}}' "$vol") == "$tag" ]]
     docker volume rm "$vol" >/dev/null
   fi
   ;;
 unrelay)
   [[ $rank == 2 ]]
   if systemctl --user is-active --quiet "$relay";then
     [[ $(systemctl --user show "$relay" -p Description --value) == 'Hy41 NFS fabric relay' ]]
     systemctl --user stop "$relay"
   fi
   ;;
 unexport) [[ -z $addr ]];remove_container;;
 *) exit 2;;
esac
