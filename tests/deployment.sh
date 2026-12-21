#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export HOME=$tmp
export INSTANTPASTE_EXPECTED_REVISION=0123456789abcdef0123456789abcdef01234567
export INSTANTPASTE_ENV_FILE="$HOME/.config/instant-paste/production.env"
unset INSTANTPASTE_REGISTRY_CONFIG
state="$HOME/.local/state/instant-paste-deploy"
mkdir -p "$HOME/bin" "$HOME/.pm2" "$(dirname "$INSTANTPASTE_ENV_FILE")"
touch "$INSTANTPASTE_ENV_FILE"
export PATH="$HOME/bin:$PATH"
printf '[{"name":"instant-paste"}]\n' > "$HOME/.pm2/dump.pm2"
printf 'running\n' > "$HOME/pm2-status"

cat > "$HOME/bin/docker" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
case $1 in
  image)
    case $2 in
      pull)
        [[ $3 == --platform && $4 == linux/arm64 ]]
        echo "pull $5" >> "$HOME/mutations"
        ;;
      inspect)
        if [[ $3 == --format ]]; then
          printf 'linux/%s %s\n' "$(cat "$HOME/architecture" 2>/dev/null || echo arm64)" "$(cat "$HOME/revision" 2>/dev/null || echo "$INSTANTPASTE_EXPECTED_REVISION")"
        fi
        ;;
      *) exit 99 ;;
    esac
    ;;
  ps)
    if [[ -s $HOME/container ]]; then echo container-id; fi
    ;;
  inspect)
    cat "$HOME/container"
    ;;
  compose)
    case $* in
      *' up -d --no-build --pull never --wait --wait-timeout 120 app')
        echo "up $INSTANTPASTE_IMAGE" >> "$HOME/mutations"
        health=healthy
        if [[ -f $HOME/fail-image ]] && grep -Fxq "$INSTANTPASTE_IMAGE" "$HOME/fail-image"; then
          health=unhealthy
        fi
        printf '%s %s\n' "$INSTANTPASTE_IMAGE" "$health" > "$HOME/container"
        [[ $health == healthy ]]
        ;;
      *' stop app')
        echo "stop $INSTANTPASTE_IMAGE" >> "$HOME/mutations"
        : > "$HOME/container"
        ;;
      *) exit 99 ;;
    esac
    ;;
  *) exit 99 ;;
esac
MOCK
cat > "$HOME/bin/pm2" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
case $1 in
  pid) if [[ $(cat "$HOME/pm2-status") == running ]]; then echo 123; fi ;;
  describe) [[ $(cat "$HOME/pm2-status") != missing ]] ;;
  stop) echo stopped > "$HOME/pm2-status" ;;
  restart|resurrect) echo running > "$HOME/pm2-status" ;;
  *) exit 99 ;;
esac
MOCK
cat > "$HOME/bin/curl" <<'MOCK'
#!/usr/bin/env bash
[[ $(cat "$HOME/pm2-status") == running ]]
MOCK
chmod +x "$HOME/bin/"*

deploy() { bash "$root/scripts/deploy-production.sh" "$@"; }
reject() {
  if deploy "$@"; then printf 'Unexpected success: %s\n' "$*" >&2; exit 1; fi
}
ref=ghcr.io/ivakalol/instant-paste@sha256:
first=${ref}$(printf '%064d' 1)
second=${ref}$(printf '%064d' 2)
third=${ref}$(printf '%064d' 3)
reject deploy "$first"
printf 'amd64\n' > "$HOME/architecture"
reject cutover "$first"
[[ ! -e $state/pending && $(cat "$HOME/pm2-status") == running ]]
printf 'arm64\n' > "$HOME/architecture"
printf '%040d\n' 2 > "$HOME/revision"
reject cutover "$first"
[[ ! -e $state/pending && $(cat "$HOME/pm2-status") == running ]]
rm -- "$HOME/revision"
echo "$first" > "$HOME/fail-image"
reject cutover "$first"
[[ ! -e $state/pending && ! -e $state/current && $(cat "$HOME/pm2-status") == running ]]
echo "$second" > "$HOME/fail-image"
deploy cutover "$first"
[[ $(cat "$state/current") == "$first" && $(cat "$state/previous") == pm2 ]]
cp "$HOME/mutations" "$HOME/before"
cp "$state/previous" "$HOME/previous-before"
deploy deploy "$first"
cmp "$HOME/mutations" "$HOME/before"
cmp "$state/previous" "$HOME/previous-before"
[[ ! -e $state/pending ]]
(
  flock -n 8
  reject deploy "$first"
) 8>"$state/lock"
reject deploy "$second"
[[ $(cat "$state/current") == "$first" && $(cat "$state/previous") == pm2 && ! -e $state/pending ]]
echo "$third" > "$HOME/fail-image"
deploy deploy "$second"
[[ $(cat "$state/previous") == "$first" ]]
printf '%s\n%s\n' "$second" "$third" > "$HOME/fail-image"
reject deploy "$third"
[[ -f $state/pending ]]
reject deploy "$second"
echo "$third" > "$HOME/fail-image"
deploy rollback
[[ $(cat "$state/current") == "$second" && $(cat "$state/previous") == "$first" && ! -e $state/pending ]]
deploy rollback
[[ $(cat "$state/current") == "$first" && $(cat "$state/previous") == "$second" ]]
# Simulate a kill after writing release markers but before removing pending.
printf '%s\n%s\n%s\n' "$first" "$third" "$second" > "$state/pending"
echo "$third" > "$state/current"
echo "$first" > "$state/previous"
deploy rollback
[[ $(cat "$state/current") == "$first" && $(cat "$state/previous") == "$second" && ! -e $state/pending ]]
# A legacy two-line checkpoint and a fresh PM2 daemon after reboot.
printf 'pm2\n%s\n' "$first" > "$state/pending"
echo missing > "$HOME/pm2-status"
deploy rollback
[[ $(cat "$HOME/pm2-status") == running && ! -e $state/current && ! -e $state/pending ]]
echo 'Deployment lifecycle checks passed.'
