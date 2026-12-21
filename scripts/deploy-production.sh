#!/usr/bin/env bash
set -euo pipefail
umask 077

dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
state="$HOME/.local/state/instant-paste-deploy"
export INSTANTPASTE_ENV_FILE="${INSTANTPASTE_ENV_FILE:-$HOME/.config/instant-paste/production.env}"
INSTANTPASTE_UID=$(id -u)
INSTANTPASTE_GID=$(id -g)
export INSTANTPASTE_UID INSTANTPASTE_GID
mkdir -p "$state"
exec 9>"$state/lock"
flock -n 9 || { echo 'A deployment or rollback is already running.' >&2; exit 1; }

valid() { [[ $1 =~ ^ghcr\.io/ivakalol/instant-paste@sha256:[0-9a-f]{64}$ ]]; }
fail() { printf '%s\n' "$1" >&2; exit 1; }
compose() {
  INSTANTPASTE_IMAGE="$1" docker compose --env-file /dev/null -f "$dir/compose.production.yml" "${@:2}"
}
healthy_image() {
  local container
  container=$(docker ps -q --filter label=com.docker.compose.project=instant-paste \
    --filter label=com.docker.compose.service=app) &&
    [[ -n $container && $container != *$'\n'* ]] &&
    [[ $(docker inspect --format '{{.Config.Image}} {{.State.Health.Status}}' "$container") == "$1 healthy" ]]
}
start_image() {
  compose "$1" up -d --no-build --pull never --wait --wait-timeout 120 app &&
    healthy_image "$1"
}
save() {
  printf '%s\n' "$2" > "$state/$1.tmp" && mv -f -- "$state/$1.tmp" "$state/$1"
}
checkpoint() {
  printf '%s\n' "$1" "$2" "$3" > "$state/pending.tmp" && mv -f -- "$state/pending.tmp" "$state/pending"
}
restore_pm2() {
  if pm2 describe instant-paste >/dev/null 2>&1; then
    pm2 restart instant-paste
  else
    node -e 'const p=require("node:fs").readFileSync(process.argv[1],"utf8");
      const apps=JSON.parse(p);
      if (apps.length !== 1 || apps[0].name !== "instant-paste") process.exit(1);' \
        "${PM2_HOME:-$HOME/.pm2}/dump.pm2" && pm2 resurrect
  fi
}
recover_pending() {
  local -a pair=()
  mapfile -t pair < "$state/pending"
  local target=${pair[0]:-} candidate=${pair[1]:-}
  valid "$candidate" || return 1
  if [[ $target == pm2 ]]; then
    compose "$candidate" stop app && restore_pm2 &&
      curl -fsS --retry 10 --retry-connrefused --retry-delay 1 -o /dev/null http://127.0.0.1:3000/ &&
      rm -f -- "$state/current" || return 1
  else
    valid "$target" || return 1
    if ! healthy_image "$target"; then start_image "$target" || return 1; fi
    save current "$target" || return 1
  fi
  # The first manual cutover used a two-line checkpoint. Retain its previous marker.
  if (( ${#pair[@]} >= 3 )); then
    local previous=${pair[2]}
    if [[ -z $previous ]]; then
      rm -f -- "$state/previous" || return 1
    else
      [[ $previous == pm2 ]] || valid "$previous" || return 1
      save previous "$previous" || return 1
    fi
  fi
  rm -f -- "$state/pending"
}

[[ -r $INSTANTPASTE_ENV_FILE ]] || fail 'Production dotenv file is unreadable.'
mode=${1:-}
if [[ $mode == rollback ]]; then
  [[ $# == 1 ]] || fail 'Usage: deploy-production.sh rollback'
  if [[ ! -f $state/pending ]]; then
    [[ -f $state/current && -f $state/previous ]] || fail 'No recorded release to roll back.'
    current=$(cat "$state/current")
    previous=$(cat "$state/previous")
    if ! valid "$current" || [[ $current == "$previous" ]] ||
      { [[ $previous != pm2 ]] && ! valid "$previous"; }; then
      fail 'No distinct valid rollback target.'
    fi
    checkpoint "$previous" "$current" "$current"
  fi
  recover_pending
  exit
fi

if [[ $# != 2 || ( $mode != deploy && $mode != cutover ) ]] || ! valid "$2"; then
  fail 'Usage: deploy-production.sh {deploy|cutover} <GHCR digest> | rollback'
fi
[[ ! -e $state/pending ]] || fail 'Recover the interrupted deployment with rollback first.'
image=$2
revision=${INSTANTPASTE_EXPECTED_REVISION:-}
[[ $revision =~ ^[0-9a-f]{40}$ ]] || fail 'Set INSTANTPASTE_EXPECTED_REVISION to the verified Git commit.'
image_identity() {
  [[ $(docker image inspect --format '{{.Os}}/{{.Architecture}} {{index .Config.Labels "org.opencontainers.image.revision"}}' "$image") == "linux/arm64 $revision" ]]
}

if [[ $mode == cutover ]]; then
  [[ ! -e $state/current ]] || fail 'Production already has a recorded image.'
  pm2 pid instant-paste | grep -Eq '^[1-9][0-9]*$'
  fallback=pm2
else
  [[ -f $state/current ]] || fail 'Run the approved first cutover manually.'
  fallback=$(cat "$state/current")
  if ! valid "$fallback" || ! healthy_image "$fallback"; then
    fail 'The recorded release is not healthy. Inspect production and use rollback if needed.'
  fi
  if [[ $fallback == "$image" ]]; then
    image_identity || fail 'The running image does not match the verified ARM64 revision.'
    echo 'Requested digest is already running and healthy.'
    exit 0
  fi
  docker image inspect "$fallback" >/dev/null
fi

pull=(docker)
if [[ -n ${INSTANTPASTE_REGISTRY_CONFIG:-} ]]; then pull+=(--config "$INSTANTPASTE_REGISTRY_CONFIG"); fi
"${pull[@]}" image pull --platform linux/arm64 "$image"
image_identity || fail 'Pulled image does not match the verified ARM64 revision.'

old_previous=
if [[ -f $state/previous ]]; then old_previous=$(cat "$state/previous"); fi
checkpoint "$fallback" "$image" "$old_previous"
if { [[ $fallback != pm2 ]] || pm2 stop instant-paste; } && start_image "$image"; then
  save previous "$fallback"
  save current "$image"
  rm -f -- "$state/pending"
else
  if ! recover_pending; then
    echo 'Automatic recovery failed. Inspect production and retry rollback.' >&2
  fi
  fail 'Candidate failed health verification.'
fi
