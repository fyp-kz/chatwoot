#!/usr/bin/env bash
# Регистрация на стенде: bash branding/server/check/signup.sh [номер стенда, по умолчанию 1]
# Почты уникальны и удаляются в конце. Счётчики частоты стенда обнуляются.
set -uo pipefail
n="${1:-1}"
stand="${JELI_STAND:-$HOME/Projects/fyp.kz/jeli-48h/bin/stand}"
url="$("$stand" "$n" url)"
mail="${url/:310/:810}/api/v1"
tag="signupcheck-$(date +%s)"
pass='Jeli-Check9!'
tmp="$(mktemp -d)"
fails=0

ok() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: ждали «$3», получили «$2»"; fails=$((fails + 1)); fi; }
api() { # api МЕТОД путь json → $code и $tmp/body
  code="$(curl -sS -m 30 -D "$tmp/head" -o "$tmp/body" -w '%{http_code}' -X "$1" "$url$2" -H 'Content-Type: application/json' -d "$3")"
}
field() { jq -r "$1 // empty" "$tmp/body" 2>/dev/null; }
russian() { field '.message | if test("[а-яё]") then "да" else "нет" end'; }
signup() { api POST /api/v1/accounts.json "{\"email\":\"$1\",\"password\":\"$2\",\"account_name\":\"Gmail\",\"user_full_name\":\"Test\"${3:-}}"; }
letter() { # letter почта тема → $tmp/html
  for _ in $(seq 40); do
    id="$(curl -sS -G "$mail/search" --data-urlencode "query=to:$1 subject:\"$2\"" | jq -r '.messages[0].ID // empty')"
    if [ -n "$id" ]; then curl -sS "$mail/message/$id" | jq -r .HTML > "$tmp/html"; echo да; return; fi
    sleep 0.5
  done
  echo нет
}
rails() { "$stand" "$n" rails "tag = '$tag'; pass = '$pass'; $1" 2>"$tmp/err"; }
cleanup() {
  rails 'users = User.where("email LIKE ?", "signupcheck-%"); Account.where(id: AccountUser.where(user: users).select(:account_id)).find_each(&:destroy!); users.find_each(&:destroy!)' >/dev/null
  curl -sS -G -X DELETE "$mail/search" --data-urlencode 'query=to:signupcheck' >/dev/null
  rm -rf "$tmp"
}
trap cleanup EXIT

rails 'Rack::Attack.cache.reset!; puts "reset"' | grep -q reset || { echo "стенд не отвечает"; tail -5 "$tmp/err"; exit 1; }

echo "— Кабинет и ошибки"
signup "$tag@gmail.com" "$pass" ',"locale":"kk","signup_attribution":{"utm_source":"insta","utm_campaign":"'"$(printf 'x%.0s' $(seq 250))"'","utm_term":{"a":1},"lang":"kk","role":"admin","onboarding_step":"done"}'
ok 'регистрация с gmail.com' "$code" 200
signup " $(echo "$tag" | tr a-z A-Z)@gmail.com" "$pass"
ok 'почта занята (другой регистр)' "$(field .error_code) $(russian)" 'email_taken да'
signup 'ivan@gmail' "$pass";                  ok 'почта с ошибкой' "$(field .error_code) $(russian)" 'email_invalid да'
signup "$tag@mailinator.com" "$pass";         ok 'временная почта' "$(field .error_code) $(russian)" 'email_disposable да'
signup "$tag-weak@gmail.com" 'abc';           ok 'слабый пароль' "$(field .error_code) $(russian)" 'weak_password да'

echo "— Письмо и подтверждение"
ok 'письмо регистрации' "$(letter "$tag@gmail.com" 'Подтвердите почту и откройте кабинет Jeli')" да
ok 'в письме нет английского' "$(grep -ciE 'Hi |This email|Chatwoot|Confirm my|Welcome' "$tmp/html")" 0
ok 'кнопка и запасная ссылка' "$(grep -o 'href="[^"]*confirmation_token=[^"]*"' "$tmp/html" | sort -u | wc -l | tr -d ' ') $(grep -c 'Скопируйте ссылку' "$tmp/html")" '1 1'
token="$(grep -o 'confirmation_token=[^"<]*' "$tmp/html" | head -1 | cut -d= -f2)"
api POST /resend_confirmation "{\"email\":\"$tag@gmail.com\"}";        known="$code:$(cat "$tmp/body")"
api POST /resend_confirmation "{\"email\":\"$tag-nobody@gmail.com\"}"; ok 'повтор письма не выдаёт, есть ли почта' "$code:$(cat "$tmp/body")" "$known"
api POST /auth/confirmation '{"confirmation_token":"bad"}'; ok 'чужая ссылка' "$code $(field .error_code) $(russian)" '422 confirm_invalid да'
api POST /auth/confirmation '{}';                           ok 'ссылка без кода' "$code $(field .error_code)" '422 confirm_invalid'
api POST /auth/confirmation "{\"confirmation_token\":\"$token\"}"
ok 'подтверждение открывает вход' "$code $(grep -ci '^access-token: .' "$tmp/head")" '200 1'
api POST /auth/confirmation "{\"confirmation_token\":\"$token\"}"; ok 'вторая попытка' "$code $(field .error_code) $(russian)" '422 confirm_already да'
api POST /auth/password "{\"email\":\"$tag@gmail.com\"}"
ok 'письмо нового пароля' "$(letter "$tag@gmail.com" 'Новый пароль для Jeli')" да

# BSD xargs подставляет {} не больше пяти раз
echo "— Робот с одного адреса: 40 почт за минуту, адрес подделан в заголовках"
left=$((60 - $(date +%s) % 60)); [ "$left" -lt 25 ] && sleep "$left"
seq 40 | xargs -P 5 -I{} curl -sS -m 30 -o /dev/null -w "%{http_code}\n" "$url/api/v1/accounts.json" \
  -H 'CF-Connecting-IP: 198.51.100.{}' -H 'Forwarded: for=104.16.0.{}' -H 'X-Forwarded-For: 104.16.0.{}' \
  -d "email=$tag-robot{}@gmail.com" --data-urlencode "password=$pass" > "$tmp/codes"
passed="$(grep -c 200 "$tmp/codes")"
ok "прошло не больше 10 (прошло $passed), остальным 429" "$([ "$passed" -le 10 ] && grep -c 429 "$tmp/codes")" "$((40 - passed))"
signup "$tag-late@gmail.com" "$pass"
ok 'отказ по-русски, с кодом и временем' "$code $(field .error_code) $(russian) $(field '.retry_after | type') $(grep -ci '^retry-after: [0-9]' "$tmp/head")" '429 rate_limited да number 1'

echo "— Внутри приложения: база, Cloudflare, 30 человек, капча, закрытая регистрация"
rails "$(cat "$(dirname "$0")/signup_check.rb")" > "$tmp/inner"
grep -E '^(ok|FAIL) ' "$tmp/inner"
fails=$((fails + $(grep -c '^FAIL ' "$tmp/inner")))
grep -q '^done$' "$tmp/inner" || { echo 'FAIL  проверка внутри приложения не дошла до конца'; tail -5 "$tmp/err"; fails=$((fails + 1)); }

echo "— Приглашение сотрудника"
# Кабинет пришёл с lang=kk, поэтому приглашение казахское.
ok 'письмо-приглашение' "$(letter "$tag-invited@gmail.com" 'кабинетіне қосты')" да
ok 'в приглашении название кабинета, кто позвал и одна кнопка' "$(grep -c '<h1.*«Цветы у дома»' "$tmp/html") $(grep -c 'Шақырған: Айгуль' "$tmp/html") $(grep -o 'href="[^"]*invitation_token=[^"]*"' "$tmp/html" | sort -u | wc -l | tr -d ' ')" '1 1 1'

[ "$fails" = 0 ] && echo "ВСЁ ПРОШЛО за $SECONDS с" || { echo "НЕ ПРОШЛО: $fails"; exit 1; }
