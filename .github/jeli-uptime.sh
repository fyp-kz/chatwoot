#!/usr/bin/env bash
# jeli-uptime.sh <адрес кабинета> [<адрес WhatsApp> <адрес Instagram>]
# Ключей нет: только открытые адреса. Каждая проверка падает после двух неудач подряд через минуту.
set -u
app=${1:?адрес кабинета}; wa=${2-}; ig=${3-}
pause=${PAUSE:-60}
body=$(mktemp); trap 'rm -f "$body"' EXIT
bad=0

# get <адрес> <код>: ответ в $body, печатает причину отказа
get() {
  local code
  code=$(curl -sS -m 20 -o "$body" -w '%{http_code}' "$1" 2>&1) || { echo "нет ответа: ${code:0:150}"; return 1; }
  [[ $code == "$2" ]] || { echo "HTTP $code: $(head -c 200 "$body")"; return 1; }
}
# Пока отдельной проверки на сервере нет, /jeli/health отдаёт страницу кабинета или 404: тогда смотрим стоковый /api.
check_app() {
  get "$app/jeli/health" 200 && jq -e '[.database, .worker, .queue] == ["ok","ok","ok"]' "$body" >/dev/null 2>&1 && return
  jq -e 'has("worker")' "$body" >/dev/null 2>&1 && { cat "$body"; return 1; }
  get "$app/widget?website_token=uptime" 404 || return 1   # запрос к базе: иначе /api сам пишет failing
  get "$app/api" 200 || return 1
  jq -e '.queue_services == "ok"' "$body" >/dev/null || { cat "$body"; return 1; }
}
check_wa() { get "$wa" 200; }
check_ig() { get "$ig/health" 200 && { jq -e '.status == "ok"' "$body" >/dev/null || { jq -c '{status, last_error}' "$body"; return 1; }; }; }

run() {
  local why
  why=$("check_$1") && { echo "OK $1"; return; }
  sleep "$pause"
  why=$("check_$1") && { echo "OK $1 со второй попытки"; return; }
  echo "::error title=Jeli: $1 не работает::$why"; bad=1
}
run app
[[ -z $wa ]] || run wa
[[ -z $ig ]] || run ig
exit $bad
