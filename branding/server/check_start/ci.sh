#!/usr/bin/env bash
# Главный путь нового владельца на стенде GitHub Actions. Берёт рабочую копию branding/ как есть, коммит не нужен.
# Работает только при включённых GitHub Actions в fyp-kz/chatwoot. Пока GitHub их заблокировал, не запускать:
# те же проверки (e2e/, signup.sh, start.sh) идут на своём стенде без GitHub.
#   ci.sh                          всё: telegram и chat по три чистых прогона, errors, signup, start
#   ci.sh telegram errors          только названные; telegram-2 это один прогон (1 как на часах, 2 рабочее время, 3 ночь)
#   ci.sh --head [...]             branding/ из последнего коммита, проверки из рабочей копии
#   ci.sh --adhoc /путь/проба.mjs  свой файл .mjs или .sh, рядом лежит ../e2e/lib.mjs
# Стенд общий с check_business/stand. Каждый запуск идёт в своей ветке auto/1-ci-*, потом она удаляется.
# Снимок и журналы открыты всему миру: никаких ключей, имён клиентов и внутренних адресов, в пробах тоже.
set -euo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
dir=branding/server/check_start
flow=.github/workflows/jeli-start-check.yml
repo=fyp-kz/chatwoot
tmp=$(mktemp -d)
branch=auto/1-ci-$(openssl rand -hex 4)
run='' state=''
finish() {
  [ -z "$run" ] || [ "$state" = completed ] || gh run cancel "$run" -R $repo >/dev/null 2>&1 || true
  [ ! -e "$tmp/pushed" ] || git push -q --no-verify origin ":refs/heads/$branch" || true
  rm -rf "$tmp"
}
trap finish EXIT
trap 'exit 130' INT TERM HUP

export GIT_INDEX_FILE=$tmp/index
stand=branding/server/check_business/stand
if [ "${1:-}" = --head ]; then
  shift
  git ls-tree -r HEAD -- branding | git update-index --index-info
  git -c core.sparseCheckout=false add -A -- $dir $stand $flow ':!*.pem' ':!*.key' ':!*.env*'
else
  git -c core.sparseCheckout=false add -A -- branding $flow ':!*.pem' ':!*.key' ':!*.env*'
fi
[ $# -gt 0 ] || set -- telegram chat errors left signup start
checks=()
while [ $# -gt 0 ]; do
  case $1 in
    --adhoc)
      file=${2:?нужен путь к файлу}; check=adhoc/$(basename "$file")
      [[ $check =~ ^adhoc/[A-Za-z0-9_-]+\.(mjs|sh)$ ]] || { echo "Нужен файл .mjs или .sh: $file" >&2; exit 2; }
      git update-index --add --cacheinfo "100644,$(git hash-object -w "$file"),$dir/$check"
      checks+=("$check"); shift ;;
    telegram|chat) checks+=("$1-1" "$1-2" "$1-3") ;;
    telegram-[123]|chat-[123]|errors|left|signup|start) checks+=("$1") ;;
    *) echo "Нет такой проверки: $1" >&2; exit 2 ;;
  esac
  shift
done
list=$(printf '"%s",' "${checks[@]}")
sha=$(git commit-tree "$(git write-tree)" -m "[${list%,}]")
unset GIT_INDEX_FILE

: > "$tmp/pushed"
git push -q --no-verify --force origin "$sha:refs/heads/$branch" 2> >(grep -v "^remote:" >&2)
for _ in {1..30}; do
  run=$(gh run list -R $repo -b "$branch" -L 1 --json databaseId -q '.[].databaseId' || true)
  [ -z "$run" ] || break
  sleep 3
done
[ -n "$run" ] || { echo "GitHub не запустил проверку за 90 секунд" >&2; exit 1; }
echo "https://github.com/$repo/actions/runs/$run"
until [ "$state" = completed ]; do
  [ $SECONDS -lt 1800 ] || { echo "Нет результата за 30 минут" >&2; exit 1; }
  sleep 8
  state=$(gh run view "$run" -R $repo --json status -q .status 2>/dev/null || true)
done

out=~/qa-out/jeli-48h/1/ci/${sha:0:9}
for check in "${checks[@]}"; do
  mkdir -p "$out/${check//\//-}"
  gh run download "$run" -R $repo -n "${check//\//-}" -D "$out/${check//\//-}" || true
done
gh run view "$run" -R $repo --json jobs -q '.jobs[] | [.conclusion, .name, .databaseId,
  ((.completedAt | fromdate) - (.startedAt | fromdate))] | @tsv' > "$tmp/jobs"
code=0
while IFS=$'\t' read -r result check job seconds; do
  echo "$result · $check · $seconds с"
  [ "$result" != success ] || continue
  code=1
  log=$out/${check//\//-}/check.log
  if [ -s "$log" ]; then grep "^FAIL" "$log" || tail -40 "$log"; else gh run view -R $repo --job "$job" --log-failed </dev/null | tail -40; fi
done < "$tmp/jobs"
[ -s "$tmp/jobs" ] || code=1
echo "Журналы: $out"
exit $code
