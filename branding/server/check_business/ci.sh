#!/usr/bin/env bash
# Проверки на стенде GitHub Actions, когда своего стенда нет. Берёт рабочую копию branding/ как есть, коммит не нужен.
#   ci.sh                           все *.rb и e2e/*.mjs
#   ci.sh preset summary            только названные (e2e/имя тоже можно)
#   ci.sh --adhoc /путь/проба.rb    свой файл .rb или .mjs, можно несколько раз и вместе с именами
# Каждый запуск идёт в своей ветке auto/4-ci-*, потом она удаляется: параллельные вызовы друг другу не мешают.
# Снимок и журналы открыты всему миру: никаких ключей, имён клиентов и внутренних адресов, в пробах тоже.
set -euo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
dir=branding/server/check_business
flow=.github/workflows/jeli-business-check.yml
repo=fyp-kz/chatwoot
tmp=$(mktemp -d)
branch=auto/4-ci-$(openssl rand -hex 4)
run='' state=''
finish() {
  [ -z "$run" ] || [ "$state" = completed ] || gh run cancel "$run" -R $repo >/dev/null 2>&1 || true
  [ ! -e "$tmp/pushed" ] || git push -q --no-verify origin ":refs/heads/$branch" || true
  rm -rf "$tmp"
}
trap finish EXIT
trap 'exit 130' INT TERM HUP

export GIT_INDEX_FILE=$tmp/index
git -c core.sparseCheckout=false add -A -- branding $flow ':!*.pem' ':!*.key' ':!*.env*'
checks=()
while [ $# -gt 0 ]; do
  if [ "$1" = --adhoc ]; then
    file=${2:?нужен путь к файлу}; check=adhoc/$(basename "$file")
    git update-index --add --cacheinfo "100644,$(git hash-object -w "$file"),$dir/$check"
    shift
  else
    check=$1
    case $check in *.rb|*.mjs) ;; e2e/*) check=$check.mjs ;; *) check=$check.rb ;; esac
  fi
  [[ $check =~ ^[A-Za-z0-9_./-]+\.(rb|mjs)$ ]] && git ls-files --error-unmatch "$dir/$check" >/dev/null 2>&1 ||
    { echo "Нет такой проверки: $check" >&2; exit 2; }
  checks+=("$check"); shift
done
if [ ${#checks[@]} -eq 0 ]; then
  while read -r file; do checks+=("${file#"$dir"/}"); done < <(git ls-files ":(glob)$dir/*.rb" ":(glob)$dir/e2e/*.mjs")
fi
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

out=~/qa-out/jeli-48h/4/ci/${sha:0:9}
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
