#!/usr/bin/env bash
# Одна команда: источник → копия под записью → пустой проект → сверка → вход и файл → отказы → уборка.
# Трогает только проекты jeli-backup-3-src и jeli-backup-3-dst.
set -euo pipefail
cd "$(dirname "$0")/../../.."
here=deployment/backup
src=jeli-backup-3-src dst=jeli-backup-3-dst
tmp=$(mktemp -d "$HOME/.jeli-backup-test.XXXXXX")   # домашняя папка видна docker и на Mac
if [ "$(uname)" = Darwin ]; then
  xbin=/Applications/OrbStack.app/Contents/MacOS/xbin
  export PATH="$xbin:$PATH" DOCKER_HOST="unix://$HOME/.orbstack/run/docker.sock" DOCKER_CONFIG="$tmp/docker"
  mkdir "$DOCKER_CONFIG"
  echo "{\"auths\":{\"https://index.docker.io/v1/\":{}},\"cliPluginsExtraDirs\":[\"$xbin\"]}" > "$DOCKER_CONFIG/config.json"
fi
for name in SECRET_KEY_BASE ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY ACTIVE_RECORD_ENCRYPTION_DETERMINISTIC_KEY \
  ACTIVE_RECORD_ENCRYPTION_KEY_DERIVATION_SALT POSTGRES_PASSWORD REDIS_PASSWORD; do
  export "$name=$(openssl rand -hex 32)"
done
export FRONTEND_URL=http://127.0.0.1:3000 TEST_PASSWORD="Aa1!$(openssl rand -hex 8)" COMPOSE_DISABLE_ENV_FILE=1
export SMTP_ADDRESS='' SMTP_PORT='' SMTP_USERNAME='' SMTP_PASSWORD='' SMTP_DOMAIN='' SMTP_AUTHENTICATION='' MAILER_SENDER_EMAIL='' \
  FIREBASE_PROJECT_ID='' FIREBASE_CREDENTIALS='' ENABLE_ACCOUNT_SIGNUP=false

export MAX_HOURS=0.1   # зависшая копия или восстановление прервётся через 6 минут, а не через 6 часов
limit=$(timeout -k 10 300 true > /dev/null 2>&1 && echo 'timeout -k 10 300' || true)   # на Mac команды нет или она другая, там предела у compose нет
dc() { $limit docker compose --progress quiet --project-directory . -f docker-compose.coolify.yaml -f $here/test/compose.yaml -p "$@"; }
db() { dc "$1" exec -T postgres psql -qAtX -U postgres -d chatwoot -c "$2"; }
rails() { dc "$1" run --rm -T --no-deps -e TEST_PASSWORD "${@:3}" rails bundle exec rails runner "$2" 2>> "$tmp/log"; }
left() { { docker ps -aq --filter name=jeli-backup-3; docker volume ls -q --filter name=jeli-backup-3; docker network ls -q --filter name=jeli-backup-3; } | wc -l | tr -d ' '; }
exec 3>&1 4>&2
cleanup() {
  code=$?
  trap - EXIT
  exec >&3 2>&4   # упали внутри команды с перенаправлением: иначе причина уходит в удаляемый журнал
  [ $code = 0 ] || tail -n 30 "$tmp/log" >&2
  docker rm -f "jeli-backup-$src" "jeli-backup-$dst" > /dev/null 2>&1 || true
  for p in $src $dst; do dc $p down -v --remove-orphans -t 2 > /dev/null 2>&1 || true; done
  [ ! -e "$tmp/root" ] || as_root "rm -rf '$tmp/root'"
  rm -rf "$tmp"
  rest=$(left) || true
  echo "Уборка: осталось контейнеров, томов и сетей: $rest"
  [ "$rest" = 0 ] || code=1
  [ $code = 0 ] && echo "ИТОГ: PASS" || echo "ИТОГ: FAIL"
  exit $code
}
trap cleanup EXIT
trap 'exit 130' HUP INT TERM
as_root() { sudo -n env -i PATH=/usr/bin:/bin HOME=/root sh -c "$1"; }   # такое же пустое окружение, как у cron
ok() { echo "PASS $*"; }
bad() { echo "FAIL $*"; exit 1; }
step() { echo; echo "== $* (${SECONDS} с)"; }
refuses() { # слово из ошибки, название, команда
  if "${@:3}" > "$tmp/out" 2>&1; then bad "$2: не отказал"; fi
  grep -q "$1" "$tmp/out" || { cat "$tmp/out"; bad "$2: отказал по другой причине"; }
  ok "отказ: $2"
}
wait_for() { # секунд, чего ждём, команда
  local end=$((SECONDS + $1))
  until "${@:3}"; do
    [ $SECONDS -lt $end ] || { cat "$tmp/out" || true; bad "за $1 с не дождались: $2"; }
    sleep 0.2
  done
}
copies="$tmp/copies"
partial() { [ -s "$(ls "$copies/$src"/.partial-*/"$1" 2> /dev/null | head -n 1)" ]; }
yes_sql() { [ "$(db $src "select exists($1)")" = t ]; }
# Команда из README по приметному слову, с путями и именем этой проверки.
readme() {
  grep -o '`[^`]*`' $here/README.md | tr -d '`' | grep -F -m 1 -- "$1" |
    sed "s#/opt/jeli-backup#$PWD/$here#g; s#/var/backups/jeli#$tmp/root#g; s#/var/log#$tmp#g; s#ПРОЕКТ#$src#g"
}
newest() { ls -d "$copies/$src"/[0-9]* | sort | tail -n 1; }
backup() { $here/backup.sh $src "$copies" "$@"; }

docker info > /dev/null 2>&1 || { trap - EXIT; rm -rf "$tmp"; echo "docker не запущен"; exit 1; }
[ "$(left)" = 0 ] || { trap - EXIT; rm -rf "$tmp"; echo "Остались части прошлой проверки jeli-backup-3-*. Удалите их"; exit 1; }

# Полный диск роняет весь docker на Mac вместе с чужими стендами.
free=$(df -Pk "$HOME" | awk 'NR == 2 {print int($4 / 1048576)}')
[ "$free" -ge 6 ] || bad "на диске $free ГБ, нужно 6"

step "Источник"
dc $src create >> "$tmp/log" 2>&1
dc $src up -d --wait --wait-timeout 120 postgres redis >> "$tmp/log" 2>&1
dc $src run --rm -T --no-deps rails bundle exec rails db:chatwoot_prepare >> "$tmp/log" 2>&1
rails $src /test/seed.rb >> "$tmp/log"
seeded=$(db $src 'select count(*) from messages')
echo "Кабинетов $(db $src 'select count(*) from accounts'), сообщений $seeded, файлов $(db $src 'select count(*) from active_storage_blobs')"

step "Запись идёт, снимаем копию"
rails $src /test/writer.rb --name $src-writer > /dev/null &
wait_for 120 'запись началась' yes_sql "select from messages having count(*) > $((seeded + 20))"

# Было бы без порядка «сначала база»: файлы, затем база.
storage=${src}_storage_data
image=pgvector/pgvector:pg16
files() { docker run --rm --network none -v "$storage:/s:ro" --entrypoint find $image /s -type f -printf '%f\n' | LC_ALL=C sort; }
keys() { db $src 'select key from active_storage_blobs' | LC_ALL=C sort; }
files > "$tmp/early"; sleep 2; keys > "$tmp/rows"
lost=$(LC_ALL=C comm -13 "$tmp/early" "$tmp/rows" | wc -l | tr -d ' ')
[ "$lost" -gt 0 ] && echo "ДО: копия «файлы, затем база» теряет файлов: $lost" || bad "запись не идёт, проверка ничего не доказывает"

start=$SECONDS
backup | tee "$tmp/out"
backup_s=$((SECONDS - start))
copy=$(newest)
at_end=$(db $src 'select count(*) from messages')
sleep 1
[ "$(db $src 'select count(*) from messages')" -gt "$at_end" ] || bad "запись остановилась раньше копии"
docker stop -t 30 $src-writer > /dev/null; wait || true
keys > "$tmp/rows"

step "Плохие копии не появляются"
count() { ls "$copies/$src" | grep -cE '^[0-9]{8}-[0-9]{6}(-incomplete)?$'; }
n=$(count)
MIN_FREE_GB=999999 refuses 'мало места' 'мало места на диске' backup
DOCKER_HOST=unix:///nowhere refuses 'Запустите от root' 'нет доступа к docker' backup
# Таблица занята: pg_dump гарантированно стоит посреди копии, скорость машины не важна.
db $src 'begin; lock table messages in access exclusive mode; select pg_sleep(100)' > /dev/null 2>&1 & lock=$!
wait_for 20 'таблица занята' yes_sql "select from pg_locks where relation = 'messages'::regclass and mode = 'AccessExclusiveLock' and granted"
backup > "$tmp/first" 2>&1 & pid=$!
wait_for 20 'pg_dump идёт' yes_sql "select from pg_locks where not granted"
partial files.tar || bad "черновик копии не виден"
refuses 'already in use' 'вторая копия одновременно' backup
docker kill "jeli-backup-$src" > /dev/null; ! wait $pid || bad "прерванная копия сказала, что всё хорошо"
MAX_HOURS=0.002 refuses 'не закончил за' 'копия зависла: прервана по времени' backup
[ "$(count)" = "$n" ] || bad "прерванная копия выглядит как готовая"
ok "прерванная копия осталась черновиком .partial"
db $src "select pg_terminate_backend(pid) from pg_stat_activity where query like '%pg_sleep(100)%' and pid <> pg_backend_pid()" > /dev/null
wait $lock || true
victim=$(db $src "select substr(key,1,2)||'/'||substr(key,3,2)||'/'||key from active_storage_blobs order by id limit 1")
move() { docker run --rm --network none -v "$storage:/s" --entrypoint mv $image "/s/$1" "/s/$2"; }
move "$victim" hidden
mkdir "$copies/$src/20200101-000000-keep"
for night in 1 2 3; do
  sleep 1; code=0; backup 1 > "$tmp/out" 2>&1 || code=$?
  [ $code = 3 ] && grep -q 'у 1 файлов нет целого оригинала' "$tmp/out" || { cat "$tmp/out"; bad "ночь $night без файла: код $code"; }
done
[ "$(count)" = 2 ] && [ "$(newest)" != "$copy" ] && [ -d "$copy" ] || { ls "$copies/$src"; bad "после трёх ночей без файла должны остаться новая и последняя целая копии"; }
rmdir "$copies/$src/20200101-000000-keep" || bad "ротация удалила копию, которую человек отложил под своим именем"
touch -t 202001010000 "$copy"
weekly=$(readme 'mmin')
[ "$(sh -c "${weekly//$tmp\/root/$copies}")" = 'СВЕЖЕЙ ЦЕЛОЙ КОПИИ НЕТ' ] || bad "неполная копия принята за целую"
ok "файл пропал на сервере: тревога каждую ночь, копии не копятся, последняя целая цела, проверка свежести это видит"
broken=$(newest)
sleep 1; MISSING_OK=1 backup > "$tmp/out" && [[ $(newest) =~ [0-9]$ ]] || { cat "$tmp/out"; bad "MISSING_OK=1 не принял старую потерю"; }
ok "MISSING_OK=1 принимает старую потерю"
heal=$(readme 'files.missing |'); heal=${heal//НЕПОЛНАЯ/$broken}
sh -c "${heal//ЦЕЛАЯ/$copy}"
sleep 1; backup > "$tmp/out" 2>&1 || { cat "$tmp/out"; bad "файл не вернулся из целой копии"; }
ok "команда из README вернула файл из целой копии, тревога прошла"
move "$victim" hidden
sleep 1; backup > "$tmp/out" 2>&1 & pid=$!
wait_for 60 'копия заметила пропажу' partial files.missing
move hidden "$victim"
wait $pid || { cat "$tmp/out"; bad "файл, дописанный во время копии, потерян"; }
ok "файл, дописанный во время копии, попал в неё"
mv "$copy" "$tmp/copy"; copy=$tmp/copy
sleep 1; backup 1 > /dev/null
[ "$(count)" = 1 ] || bad "хранится $(count) копий вместо 1"
ok "хранится столько копий, сколько просили"

restore() { $here/restore.sh $dst "$@"; }
if [ "$(uname)" = Linux ]; then
  step "Команды из README от root, как в cron"
  [ "$(as_root "$(readme 'docker ps')" | cut -d' ' -f1)" = $src ] || bad "имя проекта не найдено"
  as_root "$(readme 'backup.sh ПРОЕКТ /var/backups/jeli 7')" | grep '^Копия ' || bad "первая копия руками"
  cron=$(readme '17 3 * * *'); cron=${cron#17 3 \* \* \* }
  sleep 1; as_root "$cron"
  [ "$(as_root "ls -d '$tmp/root/$src'/2* | wc -l")" = 2 ] && grep '^Копия ' "$tmp/jeli-backup.log" || bad "строка cron"
  as_root "$(readme 'mmin')" | grep -q "^$tmp/root/$src/2" || bad "свежая копия не найдена"
  ok "имя проекта, первая копия, строка cron, проверка свежести"
  refuses 'Запустите от root' 'обычный пользователь и копия, снятая от root' restore "$tmp/root/$src/$(as_root "ls '$tmp/root/$src'" | tail -n 1)"
  refuses 'Запустите от root' 'обычный пользователь и чужая папка' $here/backup.sh $src "$tmp/root"
  since=$(date '+%F %T')
  as_root "${cron//$src/$src-none}"
  sleep 1; sudo -n journalctl -q -t jeli-backup --since "$since" | grep -q 'копия Jeli не сделана или неполная, код 1' || bad "сбой cron не попал в журнал"
  as_root "touch -d '2 days ago' '$tmp/root/$src'/2*"
  [ "$(as_root "$(readme 'mmin')")" = 'СВЕЖЕЙ ЦЕЛОЙ КОПИИ НЕТ' ] || bad "старая копия принята за свежую"
  ok "сбой виден в журнале сервера, старая копия не считается свежей"
fi

step "Восстановление в пустой проект"
SECRET_KEY_BASE=other ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY=other dc $dst create >> "$tmp/log" 2>&1
dc $dst up -d --wait --wait-timeout 120 postgres redis >> "$tmp/log" 2>&1
refuses 'ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY SECRET_KEY_BASE' 'чужие ключи' restore "$copy"
dc $dst create >> "$tmp/log" 2>&1
cp -R "$copy" "$tmp/broken"
python3 -c "import sys; f=open(sys.argv[1],'r+b'); f.seek(-5000,2); b=f.read(1); f.seek(-5000,2); f.write(bytes([b[0]^1]))" "$tmp/broken/files.tar"
refuses 'копия повреждена' 'в копии испорчен один бит' restore "$tmp/broken"
rm "$tmp/broken/SHA256SUMS"
refuses 'не похожа на законченную' 'копия без контрольных сумм' restore "$tmp/broken"
[ "$(db $dst "select count(*) from pg_tables where schemaname='public'")" = 0 ] || bad "отказ изменил базу"
start=$SECONDS
restore "$copy" | tee "$tmp/out"
restore_s=$((SECONDS - start))
grep -q 'расхождений 0$' "$tmp/out" && grep -q 'пропало или испорчено 0, не было уже в копии 0$' "$tmp/out" || bad "сверка"
deleted=$(db $dst 'select key from active_storage_blobs' | LC_ALL=C sort | LC_ALL=C comm -23 - "$tmp/rows" | wc -l | tr -d ' ')
[ "$deleted" -gt 0 ] || bad "во время копии ничего не удаляли"
ok "файлы, удалённые на источнике после снимка базы, в копии целы: $deleted"
echo "Таблица: в копии = восстановлено (непустые)"
awk -F'\t' '$2 > 0 {printf "  %s %s\n", $1, $2}' "$copy/tables.tsv"

# Независимо от самой копии: те же сообщения сравниваются прямо с источником.
last=$(db $dst 'select max(id) from messages')
sum="select count(*) || ' ' || md5(string_agg(concat_ws('|', id, conversation_id, content, created_at), ',' order by id)) from messages where id <= $last"
[ "$(db $src "$sum")" = "$(db $dst "$sum")" ] || bad "сообщения отличаются от источника"
got=$(db $dst 'select count(*) from messages'); now=$(db $src 'select count(*) from messages')
[ "$got" -gt "$seeded" ] && [ "$now" -gt "$got" ] || bad "копия снята не во время записи"
ok "сообщения совпали с источником до последней буквы: $got (до записи $seeded, после копии $now)"

step "Приложение на восстановленных данных"
start=$SECONDS
start_cmd=$(readme 'docker start'); start_cmd=${start_cmd//$src/$dst}   # команды восстановления тоже из README
sh -c "$start_cmd" >> "$tmp/log" 2>&1
healthy() { dc $dst exec -T rails wget -q -O /dev/null http://127.0.0.1:3000/health 2> /dev/null; }
wait_for 240 'приложение поднялось' healthy
boot_s=$((SECONDS - start))
seen=$(dc $dst exec -T -e TEST_PASSWORD rails ruby /test/app.rb) || bad "$seen"
[ "$(db $dst "select count(*) from active_storage_blobs where encode(decode(checksum,'base64'),'hex')='${seen#* }'")" = 1 ] || bad "скачан не тот файл"
ok "вход по паролю, диалогов ${seen% *}, файл скачан и совпал по MD5"
cat > "$tmp/keys.rb" <<'RB'
c = Channel::Telegram.order(:id).first
link = ENV.fetch('LINK', nil)
puts ['ключи', c.bot_token == '000:synthetic', c.bot_token.start_with?('{"p"'), Channel::Telegram.exists?(bot_token: '000:synthetic'),
      User.first.valid_password?(ENV.fetch('TEST_PASSWORD')), link ? !ActiveStorage::Blob.find_signed(link).nil? : ActiveStorage::Blob.first.signed_id].join(' ')
RB
keys_seen() { rails $dst "$(cat "$tmp/keys.rb")" "$@" | grep '^ключи '; }
seen=$(keys_seen); link=${seen##* }
[ "${seen% *}" = 'ключи true false true true' ] || bad "свои ключи: ${seen% *}"
seen=$(keys_seen -e "LINK=$link"); [ "${seen##* }" = true ] || bad "свои ключи, ссылка: $seen"
seen=$(keys_seen -e "LINK=$link" -e ACTIVE_RECORD_ENCRYPTION_DETERMINISTIC_KEY=other -e SECRET_KEY_BASE=other)
[ "$seen" = 'ключи false true false true false' ] || bad "чужие ключи ведут себя не так, как в README: $seen"
ok "со своими ключами токен бота читается и старая ссылка на файл жива; с чужими вместо токена шифр, ссылка мертва, а пароль подходит"

step "Непустой проект"
refuses 'приложение работает' 'приложение запущено' restore "$copy" --force
sh -c "${start_cmd//service=rails/service=sidekiq}" >> "$tmp/log" 2>&1
up() { dc $dst ps --services --status running | LC_ALL=C sort | xargs; }
[ "$(up)" = 'postgres rails redis sidekiq' ] || bad "запуск по README: $(up)"
stop_cmd=$(readme 'docker stop')
sh -c "${stop_cmd//$src/$dst}" >> "$tmp/log" 2>&1
[ "$(up)" = 'postgres redis' ] || bad "остановка по README: $(up)"
ok "команды запуска и остановки из README находят свои контейнеры"
refuses 'база не пустая' 'в базе есть данные' restore "$copy"
db $dst "delete from messages where id = $last"
docker run --rm --network none -v "${dst}_storage_data:/s" --entrypoint sh $image -c "echo x >> /s/$victim"
refuses 'пропало или испорчено 1' 'сверка видит удалённую строку и испорченный файл' restore "$copy" --verify
grep messages "$tmp/out" || bad "сверка не назвала таблицу"
dc $dst exec -T redis sh -c 'REDISCLI_AUTH=$REDIS_PASSWORD redis-cli set CHATWOOT_INSTALLATION_ONBOARDING true' > /dev/null
restore "$copy" --force
restore "$copy" --verify > /dev/null || bad "после --force числа не сошлись"
[ "$(dc $dst exec -T redis sh -c 'REDISCLI_AUTH=$REDIS_PASSWORD redis-cli dbsize')" = 0 ] || bad "redis не очищен"
[ "$(db $dst "select count(*) from pg_database where datname like 'chatwoot_before_%'")" = 1 ] || bad "прежняя база не сохранена"
ok "--force заменил данные, прежняя база сохранена, redis пуст"

min() { awk "BEGIN {printf \"%.1f\", $1 / 60}"; }
step "Время"
echo "Копия $(min $backup_s) мин, восстановление и сверка $(min $restore_s) мин, запуск приложения $(min $boot_s) мин, вся проверка $(min $SECONDS) мин"
