#!/usr/bin/env bash
# Сборка кабинета на MacBook Pro и перенос в оверлей: bash branding/build_frontend.sh
# Берёт рабочую копию как есть, те же шаги, что в .github/workflows/dashboard-build.yml. Там свою папку за собой удаляет.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
# Не вместе с проверками check.sh: памяти и места на двоих не хватает.
if [ -z "${JELI_LOCKED:-}" ]; then JELI_LOCKED=1 exec lockf -k -t 3000 /tmp/jeli-check1.lock bash branding/build_frontend.sh; fi
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
# В stdout только архив, журнал сборки идёт в stderr.
"${JELI_MBP:-$HOME/Projects/fyp.kz/jeli-48h/bin/mbp}" -- bash -c '
  set -euo pipefail
  dir=$PWD; [ "$(dirname "$dir")" = "$HOME/runs" ]
  trap "cd /; rm -rf \"$dir\"" EXIT
  exec 3>&1 1>&2
  export PATH=/opt/homebrew/bin:$HOME/.orbstack/bin:$PATH
  room=$(df -g /System/Volumes/Data | awk "END{print \$4}")
  [ "$room" -ge 5 ] || { echo "Свободно только $room ГБ, повторите позже"; exit 75; }
  docker run --rm --entrypoint ls chatwoot/chatwoot:v4.17.1 /app/public/vite/assets > stock.txt
  # shamefully_hoist нужен postcss.config.js: он берёт postcss-import, которого нет в package.json.
  npm_config_manage_package_manager_versions=false npm_config_shamefully_hoist=true \
    pnpm install --frozen-lockfile --ignore-scripts --prefer-offline --reporter=append-only
  RAILS_ENV=production NODE_ENV=production NODE_OPTIONS=--max-old-space-size=4096 node_modules/.bin/vite build
  # Только файлы, которых нет в стоковом образе; карты исходников не публикуем.
  (cd public/vite/assets && xargs rm -f < "$dir/stock.txt")
  find public/vite -name "*.map" -delete
  tar -cf - -C public vite >&3
' > "$tmp/vite.tar"
tar -xf "$tmp/vite.tar" -C "$tmp"
test -s "$tmp/vite/.vite/manifest.json"
rsync -a --delete "$tmp/vite/" branding/public/vite/
du -sh branding/public/vite
