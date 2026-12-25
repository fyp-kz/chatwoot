#!/usr/bin/env bash
# Чат на сайте при обрывах: настоящий браузер, настоящий сервер, порванная связь. Нужны Docker, Node 20+ и openssl, до 8 минут.
#   run.sh           наш код: всё должно быть PASS, строки DEFECT это известные ошибки готового виджета
#   run.sh --stock   чистый Chatwoot: должны провалиться ровно известные проверки (KNOWN в scenarios.mjs)
# Код выхода: 0 как ожидалось, 1 нет, 2 не поднялся стенд. Отчёт и снимки: ~/qa-out/check-widget. Данные ненастоящие.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
mode=overlay; [ "${1-}" != --stock ] || mode=stock
started=$(date +%s)
work=$(mktemp -d)
export OUT="$HOME/qa-out/check-widget/$mode-$(date +%m%d-%H%M%S)" MODE=$mode FRONTEND_URL=http://localhost:3104
export COMPOSE_PROJECT_NAME=jeli-widget COMPOSE_PROGRESS=quiet COMPOSE_FILE=$work/stand/compose.yaml
mkdir -p "$OUT"
cp -R "$here/../check_business/stand" "$work/stand"
cp "$here"/*.mjs "$work/"
finish() {
  code=$?
  for name in rails sidekiq; do docker compose logs --no-color --no-log-prefix "$name" > "$OUT/$name.log" 2>&1 || true; done
  docker compose down --volumes --remove-orphans >/dev/null 2>&1 || true
  rm -rf "$work"
  echo "Всего $(($(date +%s) - started)) с · отчёт $OUT"
  exit $code
}
trap finish EXIT
trap 'exit 130' INT TERM HUP
broken() { echo "Стенд не поднялся: $1" >&2; tail -40 "$OUT/prepare.log" >&2 || true; exit 2; }

cd "$work/stand"
for key in SECRET_KEY_BASE ACTIVE_RECORD_ENCRYPTION_{PRIMARY_KEY,DETERMINISTIC_KEY,KEY_DERIVATION_SALT} {POSTGRES,REDIS}_PASSWORD; do
  echo "$key=$(openssl rand -hex 32)"
done > .env
echo "STAND_PASSWORD=Aa1!$(openssl rand -hex 16)" >> .env
openssl req -x509 -newkey rsa:2048 -nodes -keyout bot.key -out bot.pem -days 2 -subj /CN=api.telegram.org 2>/dev/null
cp bot.pem ca.pem

(cd "$work" && npm install --silent --no-save playwright@1 && npx playwright install ${CI:+--with-deps} --only-shell chromium) > "$OUT/playwright.log" 2>&1 & browser=$!
docker compose pull -q postgres redis mailpit telegram proxy >> "$OUT/prepare.log" 2>&1 & images=$!
if [ $mode = stock ]; then
  docker pull -q chatwoot/chatwoot:v4.17.1 >> "$OUT/prepare.log" 2>&1 && docker tag chatwoot/chatwoot:v4.17.1 jeli:local || broken образ
else
  docker build -q -t jeli:local "$here/../.." >> "$OUT/prepare.log" 2>&1 || broken образ
fi
wait $images || broken образы
docker compose up -d --wait postgres redis mailpit telegram >> "$OUT/prepare.log" 2>&1 || broken база
cat seed.rb "$here/seed.rb" | docker compose run -T --rm --no-deps rails sh -ec \
  'bundle exec rails db:chatwoot_prepare >&2 && bundle exec rails runner -' 2>> "$OUT/prepare.log" | sed -n 's/^=> //p' > "$work/seed.json"
[ -s "$work/seed.json" ] || broken наполнение
docker compose up -d --no-build >> "$OUT/prepare.log" 2>&1 || broken сервер
for _ in {1..120}; do curl -fs -m 2 -o /dev/null $FRONTEND_URL/health && break; sleep 1; done
curl -fs -m 5 -o /dev/null $FRONTEND_URL/health || broken 'сервер молчит'
wait $browser || { tail -20 "$OUT/playwright.log" >&2; broken браузер; }
echo "Стенд готов за $(($(date +%s) - started)) с"
cd "$work"
SEED=$work/seed.json node scenarios.mjs 2>&1 | tee "$OUT/check.log"
