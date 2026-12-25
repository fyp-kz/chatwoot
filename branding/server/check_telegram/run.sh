#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
export PATH="/Applications/OrbStack.app/Contents/MacOS/xbin:$PATH" # в неинтерактивном ssh docker не виден
mode=${1:-overlay}
[[ $mode == baseline || $mode == overlay ]] || exit 2
export COMPOSE_PROJECT_NAME="jeli-tg-$mode"
qa="$HOME/qa-out/jeli-chatwoot/telegram"
export DOCKER_HOST="unix://$HOME/.orbstack/run/docker.sock" DOCKER_CONFIG="$qa/docker-config"
mkdir -p "$DOCKER_CONFIG"
echo '{"auths":{"https://index.docker.io/v1/":{}},"cliPluginsExtraDirs":["/Applications/OrbStack.app/Contents/MacOS/xbin"]}' > "$DOCKER_CONFIG/config.json"
export B0_SECRET_KEY_BASE B0_ENCRYPTION_KEY B0_DETERMINISTIC_KEY B0_ENCRYPTION_SALT
B0_SECRET_KEY_BASE=$(openssl rand -hex 64)
B0_ENCRYPTION_KEY=$(openssl rand -hex 32)
B0_DETERMINISTIC_KEY=$(openssl rand -hex 32)
B0_ENCRYPTION_SALT=$(openssl rand -hex 32)
images=$(docker compose config --images)
new=()
for image in $images; do
  docker image inspect "$image" >/dev/null 2>&1 || new+=("$image")
done
cleanup() {
  docker compose down --volumes --remove-orphans
  if ((${#new[@]})); then docker image rm "${new[@]}" || true; fi
}
trap 'cleanup > "$qa/$mode-cleanup.log" 2>&1' EXIT
trap 'exit 124' HUP INT TERM ALRM
echo "Preparing $mode"
docker compose up --wait postgres redis > "$qa/$mode-start.log" 2>&1
docker compose run --rm rails bundle exec rails db:chatwoot_prepare > "$qa/$mode-prepare.log" 2>&1
docker compose run --rm -e MODE="$mode" rails sh -ec '
  run_group() {
    GROUP="$1" timeout 300 bundle exec ruby -r/overlay/check/coverage.rb bin/rails runner /overlay/check_telegram/scenarios.rb
  }
  run_group seed
  if [ "$MODE" = overlay ]; then cp -R /overlay/app /overlay/config /app/; cp /locales/*.yml /app/config/locales/; fi
  result=0
  # По две группы сразу: на MBP одновременно живут стенды соседей.
  pair() {
    run_group "$1" &
    pid=$!
    run_group "$2" || result=1
    wait "$pid" || result=1
  }
  pair reconnect messages
  pair inbound outbound
  run_group channel || result=1
  run_group live || result=1
  exit "$result"
' 2>&1 | tee "$qa/$mode.log" | grep -E '^(PASS|FAIL|TOTAL|COVER)'
if grep "own a lock" "$qa/$mode.log"; then echo "FAIL замок отпущен не тем соединением"; exit 1; fi
