#!/usr/bin/env bash
# Первый вход, каналы, страница чата, заявка и воронка на стенде: bash branding/server/check/start.sh (около минуты).
# Создаёт свои кабинеты «Проверка старта» и удаляет их в конце.
set -u
n="${1:-1}"; stand="${JELI_STAND:-$HOME/Projects/fyp.kz/jeli-48h/bin/stand}"
url="$("$stand" "$n" url)"; mail="${url/310/810}"; tmp="$(mktemp -d)"; fails=0; run="r$RANDOM$RANDOM"
trap 'rm -rf "$tmp"' EXIT
ok() { if [ "$2" = "$3" ]; then echo "  ok  $1"; else echo "FAIL  $1: ждали «$3», получили «$2»"; fails=$((fails+1)); fi; }
has() { case "$2" in *"$3"*) echo "  ok  $1";; *) echo "FAIL  $1: нет «$3» в «${2:0:300}»"; fails=$((fails+1));; esac; }
# req КЛЮЧ МЕТОД ПУТЬ [JSON] → $code и $body. Дефисы в заголовке: с подчёркиваниями его отбрасывает прокси.
req() { code="$(curl -sS -m 30 -o "$tmp/body" -w '%{http_code}' -X "$2" -H "api-access-token: $1" -H 'Content-Type: application/json' ${4:+-d "$4"} "$url$3")"; body="$(cat "$tmp/body")"; }
get() { jq -r "$1" <<<"$body"; }

cleanup='
clean = lambda do
  Account.where("name LIKE ?", "Проверка старта%").find_each do |a|
    a.telegram_channels.each { |c| HTTParty.post("#{c.telegram_api_url}/deleteWebhook") }
    users = a.users.to_a
    a.inboxes.each { |i| Redis::Alfred.delete(Jeli::WidgetStatus.key(i.id)); i.destroy! }
    a.destroy!
    users.each { |u| u.reload.destroy! if u.email.start_with?("start-check-") }
  end
end
person = lambda do |tag, account, role, confirmed = true|
  u = User.new(name: "Проверка", email: "start-check-#{tag}-#{SecureRandom.hex(4)}@example.com", password: "Aa1!#{SecureRandom.hex(8)}")
  u.skip_confirmation! if confirmed
  u.skip_confirmation_notification!
  u.save!
  AccountUser.create!(account: account, user: u, role: role)
  u
end
cabinet = lambda do |tag, source = nil|
  attrs = { "onboarding_step" => "account_details" }
  attrs["signup_attribution"] = { "utm_source" => source, "utm_medium" => "cpc", "utm_campaign" => "k1", "lang" => "kk" } if source
  Account.create!(name: "Проверка старта #{tag}", locale: "ru", custom_attributes: attrs)
end
'
setup="$("$stand" "$n" rails "$cleanup"'
clean.call
a = cabinet.call("А", "'"$run"'"); b = cabinet.call("Б")
owner = person.call("a", a, :administrator); agent = person.call("g", a, :agent); other = person.call("b", b, :administrator)
puts "SET a=#{a.id} b=#{b.id} owner=#{owner.access_token.token} agent=#{agent.access_token.token} other=#{other.access_token.token}"' | sed -n 's/^SET //p')"
[ -n "$setup" ] || { echo "стенд не ответил"; exit 1; }
eval "$setup"; A="/api/v1/accounts/$a"

for key in "$owner" "$agent" "$other"; do req "$key" GET /api/v1/profile; ok "вход по ключу работает" "$code" 200; done

echo "Первый вход"
req "$other" PATCH "$A/onboarding" '{"onboarding_step":"account_details","name":"x","business_type":"shop"}'; ok "чужой не меняет кабинет" "$code" 401
req "$owner" PATCH "$A/onboarding" '{"onboarding_step":"account_details","name":"x","business_type":"bank"}'; ok "неизвестный вид бизнеса" "$code $(get .error_code)" "422 business_type_unknown"
has "ответ по-русски" "$(get .message)" "Выберите"
req "$owner" PATCH "$A/onboarding" '{"onboarding_step":"account_details","name":" ","business_type":"shop"}'; ok "пустое название" "$code $(get .error_code)" "422 name_blank"
req "$owner" PATCH "$A/onboarding" '{"onboarding_step":"account_details","name":"Проверка старта \"Ромашка\" & Ко","business_type":"shop"}'
ok "вид бизнеса принят, дальше каналы" "$code $(get .custom_attributes.onboarding_step) $(get .custom_attributes.timezone)" "200 inbox_setup Asia/Tashkent"
ok "название сохранено" "$(get .name)" 'Проверка старта "Ромашка" & Ко'

echo "Telegram"
tg() { req "$1" POST "/api/v1/accounts/$2/inboxes" "$(jq -n --arg t "$3" '{channel:{type:"telegram",bot_token:$t}}')"; }
tg "$owner" "$a" "привет, вот мой @bot"; ok "нет токена в тексте" "$code $(get .error_code)" "422 token_format"
tg "$owner" "$a" "401:bad"; ok "токен отвергнут" "$code $(get .error_code)" "422 token_rejected"
has "ответ по-русски" "$(get .message)" "Telegram не узнал токен"
t0=$SECONDS; tg "$owner" "$a" "408:hang"; ok "Telegram молчит" "$code $(get .error_code)" "422 telegram_unreachable"
ok "ждали не дольше 10 секунд" "$([ $((SECONDS-t0)) -le 10 ] && echo да)" да
req "$owner" GET "$A/inboxes"; ok "после ошибок ничего не создано" "$(get '.payload|length')" 0
bot="77$RANDOM$RANDOM$RANDOM"; bot="${bot:0:10}"; token="$bot:AAF_$(printf 'x%.0s' {1..31})"
text="BotFather, [25.12.2026 12:30]
Done! Congratulations on your new bot. You will find it at t.me/shop_bot.
Use this token to access the HTTP API:
$token
Keep your token secure and store it safely."
req "$owner" GET "$A"; ok "канала нет, первый вход не закончен" "$(get .custom_attributes.onboarding_step)" inbox_setup
tg "$owner" "$a" "$text"; ok "всё сообщение BotFather" "$code $(get .bot_name)" "200 jeli_${bot}_bot"
tg "$owner" "$a" "$token"; ok "тот же бот ещё раз" "$code $(get .error_code)" "422 token_taken"; has "сказано, что он уже здесь" "$(get .message)" "в вашем кабинете"
tg "$other" "$b" "$token"; ok "бот занят другим" "$code $(get .error_code)" "422 token_taken"; has "чужой кабинет не назван" "$(get .message)" "к другому кабинету. Отключите"
req "$owner" GET "$A/inboxes"; ok "канал один" "$(get '.payload|length')" 1
req "$owner" GET "$A"; ok "канал есть, первый вход закончен сам" "$(get .custom_attributes.onboarding_step)" null

echo "Чат без сайта"
req "$owner" POST "$A/inboxes" '{"name":"Чат","channel":{"type":"web_widget"}}'; inbox="$(get .id)"; site="$(get .website_token)"
ok "чат создан без адреса сайта" "$code $(get .website_url)" "200 https://jeli.kz"
req "$owner" PATCH "$A/onboarding" '{"onboarding_step":"inbox_setup"}'; ok "мастер закончен" "$code $(get .custom_attributes.onboarding_step)" "200 null"
page() { code="$(curl -sS -m 30 -b "$tmp/jar" -c "$tmp/jar" -D "$tmp/head" -o "$tmp/body" -w '%{http_code}' "$url/chat/$1")"; body="$(cat "$tmp/body")"; }
page nosuchchat; ok "неизвестная ссылка" "$code" 404; has "ответ по-русски" "$body" "Чат не найден"
page "$site"; ok "страница открылась" "$code" 200
has "название бизнеса" "$body" '<title>Проверка старта &quot;Ромашка&quot; &amp; Ко</title>'
has "не для поиска" "$(tr -d '\r' <"$tmp/head" | tr A-Z a-z)" "x-robots-tag: noindex"
auth() { sed -n "s/.*window.authToken = '\(.*\)'.*/\1/p" "$tmp/body"; }
curl -sS -o "$tmp/sent" -H "X-Auth-Token: $(auth)" -H 'Content-Type: application/json' -d '{"message":{"content":"Есть размер 38?","timestamp":"now","referer_url":""}}' "$url/api/v1/widget/messages?website_token=$site"
page "$site"; has "после перезагрузки переписка на месте" "$(curl -sS -H "X-Auth-Token: $(auth)" "$url/api/v1/widget/messages?website_token=$site")" "Есть размер 38?"
req "$owner" GET "$A/conversations"; talk="$(get '.data.payload[0].id')"
req "$owner" GET "$A/conversations/$talk/messages"; has "сообщение в кабинете" "$(get '.payload[]|select(.message_type==0)|.content')" "Есть размер 38?"
req "$owner" POST "$A/conversations/$talk/messages" '{"content":"Да, есть"}'; ok "ответ ушёл" "$code" 200

echo "Чат на сайте"
status() { req "$1" GET "/api/v1/accounts/$2/jeli/widget_status?inbox_id=$inbox"; }
curl -sS -o /dev/null -e "https://instagram.com/" "$url/chat/$site"; curl -sS -o /dev/null "$url/widget?website_token=$site"; curl -sS -o /dev/null -e "$url/chat/$site" "$url/widget?website_token=$site"
status "$owner" "$a"; ok "своя страница не считается сайтом" "$code $(get .seen)" "200 false"
curl -sS -o /dev/null -e "https://romashka.example/kontakty" "$url/widget?website_token=$site"
status "$agent" "$a"; ok "чужой сайт виден, сотруднику тоже" "$code $(get .seen) $(get .host)" "200 true romashka.example"
status "$other" "$a"; ok "чужой человек" "$code" 404
status "$other" "$b"; ok "чужой канал через свой кабинет" "$code" 404
curl -sS -o /dev/null -w '%{http_code}' "$url$A/jeli/widget_status?inbox_id=$inbox" >"$tmp/code"; ok "без входа" "$(cat "$tmp/code")" 401

echo "Предел страницы чата: 200 новых гостей в час на чат с одного адреса"
req "$other" POST "/api/v1/accounts/$b/inboxes" '{"name":"Чат","channel":{"type":"web_widget"}}'; busy="$(get .website_token)"
visit() { curl -sS -m 30 -o "$tmp/body" -w '%{http_code} %{content_type}' "$@"; }
visit -c "$tmp/own" "$url/chat/$busy" >/dev/null
for cookie in junk "$(awk '$6=="jeli_chat"{print $7}' "$tmp/jar")"; do
  seq 100 | xargs -P 5 -I{} curl -sS -m 30 -o /dev/null -b "jeli_chat=$cookie" "$url/chat/$busy?{}"
done
ok "негодная и чужая cookie не обходят предел" "$(visit -b jeli_chat=junk "$url/chat/$busy")" "429 text/html; charset=utf-8"
has "вместо JSON страница по-русски" "$(cat "$tmp/body")" "<h1>Чат пока не открылся</h1>"
ok "кто уже писал, заходит" "$(visit -b "$tmp/own" "$url/chat/$busy")" "200 text/html; charset=utf-8"
ok "чат другого магазина открыт" "$(visit "$url/chat/$site")" "200 text/html; charset=utf-8"

echo "Заявка на WhatsApp"
W="$A/jeli/whatsapp_request"
req "$owner" POST "$W" '{"phone":"8701"}'; ok "неверный номер" "$code $(get .error_code)" "422 phone_invalid"
req "$owner" POST "$W" '{"phone":"8 (701) 123-45-67"}'; ok "номер с восьмёркой" "$code $(get .phone)" "201 +77011234567"
req "$owner" POST "$W" '{"phone":"+7 701 123 45 68"}'; ok "номер с +7" "$code $(get .phone)" "201 +77011234568"
req "$owner" POST "$W" '{"phone":"7011234569"}'; ok "номер без семёрки" "$code $(get .phone)" "201 +77011234569"
req "$agent" POST "$W" '{"phone":"87011234567"}'; ok "сотрудник не подаёт" "$code" 401
req "$other" POST "$W" '{"phone":"87011234567"}'; ok "чужой человек" "$code" 404
for _ in 1 2 3 4; do req "$owner" POST "$W" '{"phone":"8701"}'; done; ok "десятая заявка за день ещё проходит" "$code $(get .error_code)" "422 phone_invalid"
req "$owner" POST "/api/v1/accounts/${a}x/jeli/whatsapp_request" '{"phone":"87011234567"}'; ok "одиннадцатая нет, другая запись номера кабинета не помогает" "$code $(get .error_code)" "429 rate_limited"
req "$owner" GET "$A"; ok "кабинет помнит заявку и остальное" "$(get '.custom_attributes | [.whatsapp_request.phone, (keys | length > 1)] | @csv')" '"+77011234569",true'
req "$owner" PATCH "$A" "{}"; ok "и после сохранения настроек" "$(get '.custom_attributes | [.whatsapp_request.phone, (keys | length > 1)] | @csv')" '"+77011234569",true'

echo "Внутри приложения"
"$stand" "$n" rails "$cleanup"'
$bad = 0
check = ->(name, got, want) { got == want ? puts("  ok  #{name}") : ($bad += 1; puts("FAIL  #{name}: ждали #{want.inspect}, получили #{got.inspect}")) }
begin
  run = "'"$run"'"
  a = Account.find('"$a"')
  check.("заявка одна, последняя", a.custom_attributes["whatsapp_request"]["phone"], "+77011234569")
  check.("вид бизнеса сохранён", a.custom_attributes["business_type"], "shop")

  c = cabinet.call("В", run)
  owner = person.call("c", c, :administrator)
  owner.update!(name: owner.email.split("@").first.tr("-", " ").capitalize)
  web = ActionDispatch::Integration::Session.new(Rails.application)
  web.host! URI(ENV["FRONTEND_URL"]).host
  call = lambda do |verb, path, body|
    web.process(verb, "/api/v1/accounts/#{path}", params: body, headers: { "api_access_token" => owner.access_token.token }, as: :json)
    [web.response.status, web.response.parsed_body]
  end

  # Наполнение: подменяем только в этом процессе
  calls = []
  Jeli.const_set(:BusinessPreset, Module.new) unless defined?(Jeli::BusinessPreset)
  Jeli::BusinessPreset.define_singleton_method(:apply) { |account:, key:, inbox: nil, locale: "ru"| calls << [account.id, key, inbox&.id, locale]; raise "сбой наполнения" }
  status, = call.(:patch, "#{c.id}/onboarding", { onboarding_step: "account_details", name: c.name, business_type: "beauty" })
  check.("сбой наполнения не мешает первому входу", [status, c.reload.custom_attributes["onboarding_step"]], [200, "inbox_setup"])
  check.("имя из почты: клиентам видно название бизнеса", owner.reload.available_name, c.name)
  check.("настоящее имя не тронуто", a.administrators.first.display_name, nil)
  status, body = call.(:post, "#{c.id}/inboxes", { name: "Чат", channel: { type: "web_widget" } })
  check.("сбой наполнения не мешает каналу", [status, c.inboxes.count], [200, 1])
  check.("наполнение вызвано без канала, потом с ним", calls, [[c.id, "beauty", nil, "kk"], [c.id, "beauty", body["id"], "kk"]])
  d = cabinet.call("Г")
  Channel::WebWidget.create!(account: d).then { |w| Inbox.create!(account: d, channel: w, name: "Чат") }
  check.("без вида бизнеса наполнения нет", calls.size, 2)
  # Кабинет старше первого входа: вида бизнеса нет, но новый канал виден всем сотрудникам
  person.call("c2", c, :agent)
  c.reload.update!(custom_attributes: c.custom_attributes.except("business_type"))
  status, body = call.(:post, "#{c.id}/inboxes", { name: "Чат 2", channel: { type: "web_widget" } })
  check.("старый кабинет: канал видят все", [status, Inbox.find_by(id: body["id"])&.members&.count], [200, 2])
  Inbox.find_by(id: body["id"])&.destroy! # дальше считаем каналы этого кабинета
  c.update!(custom_attributes: c.custom_attributes.merge("business_type" => "beauty"))

  # setWebhook: отказ и обрыв, getMe: испорченный ответ
  real = HTTParty.method(:post)
  answer = nil
  step = "/setWebhook"
  HTTParty.define_singleton_method(:post) { |link, *rest, **options, &block| link.end_with?(step) ? answer.call : real.call(link, *rest, **options, &block) }
  connect = -> { call.(:post, "#{c.id}/inboxes", { channel: { type: "telegram", bot_token: "7770001:good" } }).then { |s, b| [s, b["error_code"], Channel::Telegram.where(account: c).count, c.inboxes.count] } }
  answer = -> { Struct.new(:code) { def success? = false }.new(400) }
  check.("setWebhook отказал: канала нет", connect.call, [422, "webhook_failed", 0, 1])
  answer = -> { raise Errno::ECONNRESET }
  check.("setWebhook оборвался: канала нет", connect.call, [422, "telegram_unreachable", 0, 1])
  # Второе из двух одновременных нажатий: проверка прошла, остановила база
  answer = -> { raise ActiveRecord::RecordNotUnique, "duplicate" }
  check.("двойное нажатие: понятный ответ", connect.call.first(2), [422, "token_taken"])
  broken = Struct.new(:code, :body) { def success? = true; def parsed_response = JSON.parse(body) }
  answer = -> { broken.new(200, "{}") }
  check.("setWebhook ответил 200 без результата: канала нет", connect.call, [422, "webhook_failed", 0, 1])
  step = "/getMe"
  check.("getMe ответил 200 без результата", connect.call, [422, "telegram_unreachable", 0, 1])
  answer = -> { broken.new(200, "<html>") }
  check.("getMe ответил 200 не JSON", connect.call, [422, "telegram_unreachable", 0, 1])
  HTTParty.define_singleton_method(:post, real)

  # Письмо команде: одно на номер
  ENV["JELI_TEAM_EMAIL"] = "#{run}@jeli.test"
  2.times { call.(:post, "#{c.id}/jeli/whatsapp_request", { phone: "+7 705 000 00 01" }) }

  # Воронка. А прошёл всё; В: вход и канал, от клиента только «Старт», ответ только заметкой и роботом; Д: лишь регистрация, но с каналом; Г без меток.
  contact = ContactInboxWithContactBuilder.new(inbox: c.inboxes.first, contact_attributes: { name: "Гость" }).perform
  talk = Conversation.create!(account: c, inbox: c.inboxes.first, contact: contact.contact, contact_inbox: contact)
  talk.messages.create!(account: c, inbox: talk.inbox, message_type: :outgoing, private: true, sender: owner, content: "заметка")
  talk.messages.create!(account: c, inbox: talk.inbox, message_type: :incoming, sender: contact.contact, content: "/start")
  talk.messages.create!(account: c, inbox: talk.inbox, message_type: :outgoing, content: "робот")
  e = cabinet.call("Д", "#{run}-2")
  person.call("e", e, :administrator, false)
  Channel::WebWidget.create!(account: e).then { |w| Inbox.create!(account: e, channel: w, name: "Чат") }
  old = cabinet.call("Е", run)
  old.update_columns(created_at: 3.days.ago)

  report = Jeli::Funnel.report(from: 1.day.ago, to: Time.current)
  mine = report[:accounts].select { |r| r[:labels]["utm_source"].to_s.start_with?(run) }
  steps = Jeli::Funnel::STEPS.keys
  check.("воронка: кабинеты и шаги", mine.to_h { |r| [r[:id], steps.map { |s| r[s] ? 1 : 0 }] }, { a.id => [1, 1, 1, 1, 1], c.id => [1, 1, 1, 0, 0], e.id => [1, 0, 1, 0, 0] })
  check.("воронка: итоги по источникам", report[:by_source].select { |g| g[:utm_source].to_s.start_with?(run) }.map { |g| [g[:utm_source], g[:utm_medium], *g.values_at(*steps)] }.sort,
         [[run, "cpc", 2, 2, 2, 1, 1], ["#{run}-2", "cpc", 1, 0, 1, 0, 0]])
  check.("воронка: общий итог = сумма строк", report[:totals], steps.index_with { |s| report[:accounts].count { |r| r[s] } })
  hand = [a.created_at, a.account_users.order(:id).first.user.confirmed_at, a.inboxes.minimum(:created_at), a.messages.incoming.minimum(:created_at), a.messages.outgoing.where(private: false, sender_type: "User").minimum(:created_at)]
  check.("воронка: времена", mine.find { |r| r[:id] == a.id }.values_at(*steps).map(&:to_f), hand.map(&:to_f))
  check.("воронка: без имён, телефонов и текста", report.to_json.match?(/Ромашка|Гость|7011234|38\?/), false)
rescue StandardError => e
  $bad += 1
  puts "FAIL  #{e.class}: #{e.message.first(300)}", e.backtrace.first(3)
ensure
  clean.call
end
puts "RUBY #{$bad}"' >"$tmp/ruby" 2>&1
grep -E '^(  ok|FAIL|/app)' "$tmp/ruby"; last="$(sed -n 's/^RUBY //p' "$tmp/ruby")"
[ -n "$last" ] || { tail -20 "$tmp/ruby"; last=1; }
fails=$((fails+last))
for _ in 1 2 3 4 5 6 7 8; do letters="$(curl -sS "$mail/api/v1/search?query=to:$run@jeli.test" | jq .messages_count)"; [ "$letters" = 0 ] || break; sleep 1; done
ok "письмо команде одно" "$letters" 1
echo; [ "$fails" = 0 ] && echo "ВСЁ ПРОШЛО" || { echo "ОШИБОК: $fails"; exit 1; }
