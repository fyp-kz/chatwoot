# Выкладка и откат Jeli

Репетиция 25.12: рабочая `c96a5e652` → новая `6c3061340` → обратно. Данные выдуманные, 4 кабинета, поток сообщений не прекращался:

| | люди видели ошибку | потеряно | дублей | данные |
|---|---|---|---|---|
| Выкладка | 18–50 с, дольше на загруженной машине; на Docker старше 25 от 45 с | 0 | 0 | целы |
| Откат | 18–35 с; на Docker старше 25 не измерен | 0 | 0 | целы |

На рабочем сервере дольше: он медленнее, а раньше выкладка вместе со сборкой занимала 4–5 минут. Сообщения из Telegram за это время не теряются, он повторяет их сам. Миграций базы в этой выкладке нет, поэтому откатить можно в любой момент без копии.

## До

1. В папке репозитория. Первый номер: СТАРЫЙ, второй: НОВЫЙ, его выкладываем. Запишите оба. СТАРЫЙ сверьте в Coolify с последней успешной выкладкой: ветка могла уйти вперёд без Redeploy. Не совпал: СТАРЫЙ тот, что в Coolify. На «command not found: #» от строк с `#` внимания не обращайте.

```sh
# версии
same() { git fetch -q origin $1 && git rev-parse FETCH_HEAD && git diff --shortstat $2 FETCH_HEAD -- docker-compose.coolify.yaml branding; }
same deploy/fyp c96a5e652; same auto/integration 6c3061340
```

   Под номером есть строка `… files changed`: это уже не то, что репетировали. Повторите `rehearse.py --pack` и репетицию; закончилась не `ИТОГ: PASS`: не выкладывайте. Потом впишите сюда новые номера.
2. На сервере, от root (`sudo -i`). Имя проекта: первый столбец в строке с Jeli.

```sh
# проект
docker ps -a --filter label=com.docker.compose.service=sidekiq --format '{{.Label "com.docker.compose.project"}}  {{.Image}}'
```

3. Подставьте его вместо ПРОЕКТ. Эти две строки нужны в каждом новом окне терминала:

```sh
# имена
P=ПРОЕКТ
box() { docker ps -q --filter label=com.docker.compose.project=$P --filter label=com.docker.compose.oneoff=False --filter label=com.docker.compose.service=$1; }
```

4. Снимите копию (`deployment/backup/README.md`). Код не 0: не выкладывайте.

```sh
# копия
/opt/jeli-backup/backup.sh $P /var/backups/jeli 7
```

5. Запишите числа и вывод команды «ошибки» (ниже), чтобы потом сравнить. Свободно меньше 5 ГБ: сначала освободите место.

```sh
# числа
docker exec $(box postgres) psql -U postgres -d chatwoot -Atc "select 'кабинетов', count(*) from accounts union all select 'диалогов', count(*) from conversations union all select 'сообщений', count(*) from messages union all select 'файлов', count(*) from active_storage_blobs union all select 'миграций', count(*) from schema_migrations"
df -h / | tail -n 1; docker version --format 'docker {{.Server.Version}}'
```

6. Coolify → chatwoot → Environment Variables: `JELI_TEAM_EMAIL`, почта команды для заявок «Подключите мне WhatsApp». Пусто: письма о заявках никому не придут.

## Выложить

1. На своём компьютере, в отдельном окне. Печатает строку, когда ответ сайта меняется: 200 работает, остальное простой.

```sh
# простой
for i in $(seq 3600); do echo "$(date +%T) $(curl -s -m 5 -o /dev/null -w '%{http_code}' https://app.jeli.kz/app/login)"; sleep 1; done | awk '$2 != was { print; fflush(); was = $2 }'
```

2. `git push origin НОВЫЙ:refs/heads/deploy/fyp`. Отказ «non-fast-forward»: остановитесь, в рабочей ветке есть чужое.
3. Coolify → chatwoot → Git Source: в поле Commit SHA стоит `HEAD`. Нажмите **Redeploy**: сама выкладка не начинается.

## Проверить

Когда Coolify закончит (до этого отвечает прежняя версия). Команда ждёт до 10 минут молча и всегда заканчивается одной строкой:

Новую версию от старой команда отличает по адресу `/jeli/health`, которого раньше не было. Это годится только для этой выкладки: в следующий раз сверяйте номер в Coolify.

```sh
# после
s=https://app.jeli.kz; end=$((SECONDS + 600)); ask() { curl -s -m 9 -o /dev/null -w '%{http_code}' $s/$1; }
while :; do
  login=$(ask app/login); api=$(curl -fs -m 9 $s/api | grep -q '"queue_services":"ok","data_services":"ok"' && echo ok); health=$(ask jeli/health)
  case "$login $api $health" in '200 ok 200') echo 'РАБОТАЕТ НОВАЯ версия'; break;; '200 ok 404') echo 'РАБОТАЕТ СТАРАЯ версия'; break;; esac
  [ $SECONDS -lt $end ] || { echo "НЕ РАБОТАЕТ: вход $login, база и очередь ${api:-нет}, здоровье $health"; break; }; sleep 3
done
```

`НЕ РАБОТАЕТ`: откатывайте. Вход не 200: люди не войдут. Здоровье 503: лежит база или очередь. 000: сервер не отвечает.

```sh
# ошибки
for s in rails sidekiq; do n=$(box $s); [ "$n" ] || { echo "$s: контейнера нет, он упал или P неверное"; continue; }
  docker logs $n 2>&1 | grep -vE 'FATAL -- : (\[[^]]*\] *)?$|RoutingError' | grep -oE '(ERROR|FATAL) .*|[A-Z][A-Za-z:]*(Error|Exception|ConnectionBad)[^"\\]{0,90}' | sed -E 's/[0-9a-f-]{8,}|[0-9]+/N/g' | cut -c1-150 | sort | uniq -c | sort -rn | head -n 20 | sed "s/^/$s/"; done
```

Пусто: ошибок нет. Строка, которая была и до выкладки, не новая. После отката ещё бывает `uninitialized constant Jeli::…`: старая версия не знает задач новой. Из-за письма той же новой задачи рядом стоит `Error performing ActionMailer::MailDeliveryJob`. Запросы несуществующих адресов команда не показывает, это обычный шум.

Команда «числа» ещё раз: ничего не уменьшилось, миграций столько же.
Глазами: войдите, откройте старый диалог с файлом, напишите пробному боту с телефона и ответьте из Jeli.

## Откатить

Когда: `НЕ РАБОТАЕТ`, не входит, сообщения не приходят, ошибок всё больше.

1. Если не горит, дождитесь пустого ответа. Здесь задачи, которых старая версия не знает:

```sh
# очередь
docker exec $(box redis) sh -c 'export REDISCLI_AUTH=$REDIS_PASSWORD; for z in schedule retry; do redis-cli zrange $z 0 -1; done; for q in $(redis-cli smembers queues); do redis-cli lrange queue:$q 0 -1; done' | grep -oE '"job_class":"Jeli::[A-Za-z:]+|"arguments":\["Jeli::[A-Za-z:]+' | grep -oE 'Jeli::[A-Za-z:]+' | sort | uniq -c
```

   Не дождались: сайт не сломается, но утреннее письмо из очереди не уйдёт, а у сообщения останется «Файл пока не загрузился», файл попросите прислать ещё раз.
2. Coolify → Git Source → Commit SHA: СТАРЫЙ → Save → **Redeploy**. Копию не восстанавливайте: она сотрёт новые сообщения.
3. Раздел «Проверить». Должно быть `РАБОТАЕТ СТАРАЯ версия`. После исправления верните в Commit SHA `HEAD`.

## Только человек

Вход в Coolify и на сервер, push в `deploy/fyp`, кнопка Redeploy, чья почта будет в `JELI_TEAM_EMAIL`, `JELI_DAILY_SUMMARY=true` (письма владельцам, на другой день после выкладки), проверка с настоящего телефона.

## Репетиция

`rehearse.py --page` за 20 секунд проверяет команды «после» и «ошибки» на нарочных поломках. `rehearse.py --pack` берёт обе версии из git, `rehearse.py` проводит выкладку и откат (docker, 5 ГБ, 4 минуты) и выполняет команды с этой страницы. Не проверяет: сам Coolify, Traefik и Cloudflare, настоящий Telegram, скорость рабочего сервера, команду `git push`.
