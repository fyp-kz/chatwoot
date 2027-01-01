# app.jeli.kz перед первым клубом: что осталось сделать на сервере

Переписано 27 декабря 2026 по ветке `deploy/fyp` после работы 24–25 декабря. Выкладка, откат и копии
теперь описаны в репозитории, этот файл их не повторяет, а только собирает, что ещё нужно сделать руками.
Живой сервер при подготовке не проверялся: сначала посмотреть, что из этого уже сделано.

Команды `rails runner` запускаются в терминале контейнера `rails` (Coolify → приложение → Terminal):

```sh
cd /app && bundle exec rails runner '<код>'
```

## 1. Выкладка новой версии

По `deployment/release/README.md`: репетиция, копия перед выкладкой, Redeploy, проверка, откат. Там же
переменные `JELI_TEAM_EMAIL` (почта команды для заявок WhatsApp) и `JELI_DAILY_SUMMARY=true` (утреннее
письмо владельцам, на другой день после выкладки).

## 2. Почта

`docs/deploy-fyp.md` по-прежнему говорит, что `SMTP_ADDRESS` пуст. Новые экраны шлют письма: приглашение
сотрудника, сброс пароля, утреннее письмо, заявки команде. Без почты это молча не работает.

1. Почтовый сервис с SMTP. **Если он просит карту или платный тариф, сначала согласовать с Науаном.**
2. SPF и DKIM для `jeli.kz` в Cloudflare (DNS only).
3. Coolify → Environment Variables: `SMTP_ADDRESS`, `SMTP_PORT=587`, `SMTP_USERNAME`, `SMTP_PASSWORD`,
   `SMTP_AUTHENTICATION=login`, `SMTP_DOMAIN=jeli.kz`, `MAILER_SENDER_EMAIL=Jeli <noreply@jeli.kz>`. Redeploy.
4. Проверка:

   ```sh
   cd /app && bundle exec rails runner 'ActionMailer::Base.mail(from: ENV["MAILER_SENDER_EMAIL"], to: "СВОЙ_АДРЕС", subject: "Jeli: проверка почты", body: "Почта работает").deliver_now'
   ```

## 3. Название Jeli на рабочем сервере

Значения уже есть в `branding/server/check/brand_stand.rb` (так их ставит проверочный стенд). На рабочем
сервере проверить и, если там ещё «Chatwoot», выполнить тот же файл плюс одну строку, которой в нём нет:
`DISPLAY_MANIFEST=false` убирает баннер «доступна новая версия Chatwoot» у админов.

На сервере, в папке с репозиторием, с `P` и `box` из `deployment/release/README.md` (раздел «До», шаг 3):

```sh
docker exec $(box rails) bundle exec rails runner "$(cat branding/server/check/brand_stand.rb)"
docker exec $(box rails) bundle exec rails runner 'InstallationConfig.find_or_initialize_by(name: "DISPLAY_MANIFEST").update!(value: false); GlobalConfig.clear_cache'
```

`brand_stand.rb` в образ не попадает, поэтому его текст передаётся из репозитория. Он же ставит `DISABLE_META_INBOX_CREATION` и `DISABLE_META_MESSAGE_SENDING`, как на стенде.

## 4. Регистрация с сайта

Кнопка «Начать бесплатно» на новом сайте ведёт на регистрацию в app.jeli.kz. Она работает, только если
`ENABLE_ACCOUNT_SIGNUP` включён (Super Admin → App Configs). В `docs/deploy-fyp.md` он выключен. Включать,
когда сайт с этой кнопкой выкладывают.

## 5. Копии

По `deployment/backup/README.md`: cron на сервере, проверка раз в неделю, копия вне сервера и ключи
отдельно в менеджере паролей. **Хранилище вне сервера с картой или оплатой согласовать с Науаном.**

## Проверка перед первым клубом

1. Приглашение приходит, пароль ставится по ссылке, сброс работает.
2. На входе, во вкладке и в письмах Jeli, баннера обновления нет.
3. Регистрация с сайта открывает новый кабинет.
4. Есть ночная копия, и её забирают с сервера.
5. Тестовый Telegram-бот: сообщение приходит, ответ возвращается.
