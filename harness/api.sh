#!/usr/bin/env bash
# The key is local to the head. Never put it in the worker bundle or log it.
api_url=http://${master:?}:8888
api_file="$PWD/api.keys"
api_key(){
  [[ -f "$api_file" && ! -L "$api_file" && $(stat -c '%u:%a' "$api_file") == "$(id -u):600" ]] || {
    echo "Expected a private api.keys file (mode 0600)." >&2; return 1;
  }
  local line
  line=$(cat "$api_file")
  [[ $line =~ ^hy41\[inference,read\]:\ ([a-zA-Z0-9._-]+)$ ]] || {
    echo "Expected hy41[inference,read] followed by a colon, a space and one key." >&2; return 1;
  }
  printf '%s\n' "${BASH_REMATCH[1]}"
}
ensure_api_key(){
  if [[ ! -e $api_file && ! -L $api_file ]]; then
    (umask 077; set -C; printf 'hy41[inference,read]: dummy\n' > "$api_file")
  fi
  api_key >/dev/null
}
api_get(){
  local key
  key=$(api_key) || return 1
  printf 'Authorization: Bearer %s\n' "$key" | curl --noproxy '*' -fsS --max-time 5 --header @- "$api_url/$1"
}
