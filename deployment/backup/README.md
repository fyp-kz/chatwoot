# Копия Jeli и восстановление

На сервере нужен только docker, все команды от root (`sudo -i`). Копируются база и файлы клиентов. Приложение не останавливается.

## Включить (один раз, на сервере)

1. Положите папку `deployment/backup` на сервер, например в `/opt/jeli-backup`.
2. Узнайте имя проекта. Это первый столбец в строке с Jeli:
   `docker ps -a --filter label=com.docker.compose.service=sidekiq --format '{{.Label "com.docker.compose.project"}}  {{.Image}}'`
3. Сделайте первую копию руками, хранить 7 последних:
   `/opt/jeli-backup/backup.sh ПРОЕКТ /var/backups/jeli 7`
4. Добавьте строку в `crontab -e` (каждую ночь в 03:17 по часам сервера):
   `17 3 * * * /opt/jeli-backup/backup.sh ПРОЕКТ /var/backups/jeli 7 >> /var/log/jeli-backup.log 2>&1 || logger -p user.err -t jeli-backup "копия Jeli не сделана или неполная, код $?"`
5. **Как заметить, что копии прекратились.** Молчание cron не значит, что копия есть. Раз в неделю:
   `find /var/backups/jeli/ПРОЕКТ/2*[0-9] -maxdepth 0 -mmin -1560 | grep . || echo "СВЕЖЕЙ ЦЕЛОЙ КОПИИ НЕТ"`
   Причина сбоя в `/var/log/jeli-backup.log`. Проверяйте и там, куда копии увозят: мёртвый сервер сам о себе не напишет.

Код 0: копия целая. Другой код, кроме 3: копии нет. Папка `.partial-…` не копия.
**Код 3 и папка `…-incomplete`:** база скопирована вся, но у файлов из списка `files.missing` на сервере нет целого оригинала. Так будет каждую ночь, пока вы не вмешаетесь. Старые копии удаляются как обычно, а последняя целая хранится сверх счёта. Верните файлы из неё, вместо НЕПОЛНАЯ и ЦЕЛАЯ полные пути к папкам:
`cut -d' ' -f3- НЕПОЛНАЯ/files.missing | sed 's#^#./#' | docker run --rm -i --volumes-from $(docker ps -aq --filter label=com.docker.compose.project=ПРОЕКТ --filter label=com.docker.compose.oneoff=False --filter label=com.docker.compose.service=rails) -v ЦЕЛАЯ:/c:ro --entrypoint tar pgvector/pgvector:pg16 -C /app/storage --numeric-owner -xf /c/files.tar -T -`
Вернуть неоткуда: впишите в строку cron перед `/opt/jeli-backup/backup.sh` слово `MISSING_OK=число`, и копии снова станут обычными.
Если после копии останется меньше 2 ГБ, скрипт откажет (`MIN_FREE_GB`). Через 6 часов зависшая копия прервётся (`MAX_HOURS`).

## Хранить отдельно

- **Копии вне сервера.** Диск сервера умирает вместе с ними. После ночной копии другая машина или хранилище у другого поставщика забирает папку. Внутри переписка клиентов: шифруйте до отправки. У сервера не должно быть права удалять то, что уже увезено.
- **Ключи**, в менеджере паролей, не рядом с копией: `SECRET_KEY_BASE`, `ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY`, `ACTIVE_RECORD_ENCRYPTION_DETERMINISTIC_KEY`, `ACTIVE_RECORD_ENCRYPTION_KEY_DERIVATION_SALT`. Без них токены ботов и каналов не прочитать.

В копии лежат отпечатки ключей, и `restore.sh` откажет, если ключи другие. Без этой проверки ошибка тихая: вход по паролю работает, но с чужими `ACTIVE_RECORD_ENCRYPTION_*` сообщения из Telegram не приходят и вместо токена бота видно `{"p":"…`, а с чужим `SECRET_KEY_BASE` не открываются старые ссылки на файлы и из писем, посетители чата на сайте теряют свой диалог. Ключи потеряны навсегда: `OTHER_KEYS=1`, затем заново подключить все каналы.

## Восстановить

**Копия не должна работать рядом с живым Jeli.** Сохранение канала переведёт Telegram на неё, а sidekiq начнёт слать письма, рассылки и забирать почту. Для репетиции: другая машина, сеть `internal: true`, sidekiq не запускать (пример: `test/compose.yaml`). Для настоящей замены: сначала остановите старый Jeli командой из шага 2 с его именем.

1. Создайте проект из того же `docker-compose.coolify.yaml`, той же версии и с **теми же ключами**.
   Имя нового проекта: снова команда из «Включить», шаг 2, строка, которой раньше не было. Ниже ПРОЕКТ это оно.
2. Остановите `rails` и `sidekiq`, `postgres` и `redis` пусть работают:
   `for s in rails sidekiq; do docker ps -q --filter label=com.docker.compose.project=ПРОЕКТ --filter label=com.docker.compose.service=$s | xargs -r docker stop; done`
3. `/opt/jeli-backup/restore.sh ПРОЕКТ /путь/к/копии`
   Coolify запускает всё сразу, и база уже не пустая. Проверьте, что имя проекта новое, и добавьте `--force`. Прежняя база останется под именем `chatwoot_before_…`.
4. Должно быть `расхождений 0` и `пропало или испорчено 0`. Повторить сверку до запуска: `/opt/jeli-backup/restore.sh ПРОЕКТ /путь/к/копии --verify`.
5. Запустите `rails`, через 1–3 минуты войдите и откройте диалог с файлом:
   `docker ps -aq --filter label=com.docker.compose.project=ПРОЕКТ --filter label=com.docker.compose.oneoff=False --filter label=com.docker.compose.service=rails | xargs docker start`
   Всё на месте: та же команда, но в конце `service=sidekiq` вместо `service=rails`.
6. Если адрес сайта изменился, пересохраните каждый Telegram-канал.

## Чего в копии нет

- Всё, что пришло после копии: до суток при ночном запуске.
- redis: сообщения и письма, стоявшие в очереди, неотправленные ответы, черновики, статусы «в сети». Диалоги, пароли и входы лежат в базе.
- Файл, созданный и удалённый за минуты самой копии. Такие перечислены в `files.missing`.

## Проверка

`deployment/backup/test/run.sh` (docker, 6 ГБ диска) проходит весь путь на выдуманных данных и убирает за собой.
