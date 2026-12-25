#!/usr/bin/env bash
# Сборка кабинета на GitHub (около 5 минут) и перенос в оверлей: bash branding/build_frontend.sh
# Незакоммиченный код уходит временной веткой auto/1-build; рабочая ветка и индекс не меняются.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
repo=fyp-kz/chatwoot; branch=auto/1-build
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
export GIT_INDEX_FILE="$tmp/index"
git read-tree HEAD
git add -A app config .github/workflows/dashboard-build.yml
sha="$(git commit-tree "$(git write-tree)" -p HEAD -m 'build: кабинет для проверки')"
unset GIT_INDEX_FILE
git push -qf origin "$sha:refs/heads/$branch"
for _ in $(seq 30); do
  run="$(gh run list -R $repo -b $branch -c "$sha" --json databaseId -q '.[0].databaseId')"
  [ -n "$run" ] && break; sleep 4
done
echo "https://github.com/$repo/actions/runs/$run"
until [ "$(gh run view "$run" -R $repo --json status -q .status)" = completed ]; do sleep 10; done
gh run view "$run" -R $repo --json conclusion -q .conclusion | grep -qx success || { gh run view "$run" -R $repo --log-failed | tail -40; exit 1; }
gh run download "$run" -R $repo -n vite -D "$tmp/vite"
test -s "$tmp/vite/.vite/manifest.json"
rsync -a --delete "$tmp/vite/" branding/public/vite/
du -sh branding/public/vite
