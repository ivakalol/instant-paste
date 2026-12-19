#!/usr/bin/env bash
set -euo pipefail
umask 077

dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
state="$HOME/.local/state/instant-paste-deploy"
export INSTANTPASTE_ENV_FILE="${INSTANTPASTE_ENV_FILE:-$HOME/GitHub/instant-paste/.env}"
export INSTANTPASTE_UID=$(id -u) INSTANTPASTE_GID=$(id -g)
mkdir -p "$state"
exec 9>"$state/lock"
flock -n 9 || { echo 'A deployment or rollback is already running.' >&2; exit 1; }

valid() { [[ $1 =~ ^ghcr\.io/ivakalol/instant-paste@sha256:[0-9a-f]{64}$ ]]; }
compose() {
  INSTANTPASTE_IMAGE="$1" docker compose --env-file /dev/null -f "$dir/compose.production.yml" "${@:2}"
}
start_image() {
  compose "$1" up -d --no-build --pull never --wait --wait-timeout 120 app
}
save() {
  printf '%s\n' "$2" > "$state/$1.tmp" && mv -f -- "$state/$1.tmp" "$state/$1"
}
restore() {
  local fallback=$1 candidate=$2
  if [[ $fallback == pm2 ]]; then
    compose "$candidate" stop app && pm2 restart instant-paste &&
      curl -fsS --retry 10 --retry-connrefused --retry-delay 1 -o /dev/null http://127.0.0.1:3000/
  else
    valid "$fallback" && start_image "$fallback"
  fi
}

[[ -r $INSTANTPASTE_ENV_FILE ]] || { echo 'Existing dotenv file is unreadable.' >&2; exit 1; }
mode=${1:-}
if [[ $mode == rollback ]]; then
  [[ $# == 1 ]]
  if [[ -f $state/pending ]]; then
    mapfile -t pair < "$state/pending"
  else
    pair=("$(cat "$state/previous")" "$(cat "$state/current")")
  fi
  valid "${pair[1]}"
  restore "${pair[@]}"
  if [[ ${pair[0]} == pm2 ]]; then
    rm -f -- "$state/current"
  else
    save current "${pair[0]}"
  fi
  rm -f -- "$state/pending"
  exit 0
fi

[[ $# == 2 && ( $mode == deploy || $mode == cutover ) ]] && valid "$2" ||
  { echo 'Usage: deploy-production.sh {deploy|cutover} <GHCR digest> | rollback' >&2; exit 1; }
[[ ! -e $state/pending ]] || { echo 'Recover the interrupted deployment with rollback first.' >&2; exit 1; }
image=$2
if [[ $mode == cutover ]]; then
  [[ ! -e $state/current ]]
  pm2 pid instant-paste | grep -Eq '^[1-9][0-9]*$'
  fallback=pm2
else
  [[ -f $state/current ]] || { echo 'Run the approved first cutover manually.' >&2; exit 1; }
  fallback=$(cat "$state/current")
  valid "$fallback"
fi
pull=(docker)
if [[ -n ${INSTANTPASTE_REGISTRY_CONFIG:-} ]]; then pull+=(--config "$INSTANTPASTE_REGISTRY_CONFIG"); fi
"${pull[@]}" image pull --platform linux/arm64 "$image"
docker image inspect "$image" >/dev/null

printf '%s\n' "$fallback" "$image" > "$state/pending.tmp"
mv -f -- "$state/pending.tmp" "$state/pending"
if { [[ $fallback != pm2 ]] || pm2 stop instant-paste; } && start_image "$image"; then
  if [[ $fallback != "$image" ]]; then save previous "$fallback"; fi
  save current "$image"
  rm -f -- "$state/pending"
else
  if restore "$fallback" "$image"; then rm -f -- "$state/pending"; fi
  echo 'Candidate failed health verification. Review service status and the rollback checkpoint.' >&2
  exit 1
fi
