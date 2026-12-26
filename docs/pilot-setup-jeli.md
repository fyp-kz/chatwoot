# app.jeli.kz перед первым клиентом: что сделать на сервере

Черновик от 20 декабря 2026. Закрывает четыре блокера из проверки 12 декабря: нет почты, на входе и в
письмах «Chatwoot», баннер обновления, нет резервных копий. Всё ниже делается в Coolify (переменные и
терминал контейнера), образ пересобирать не нужно. Живой сервер при подготовке не проверялся: сначала
посмотреть, что из этого уже сделано.

Команды `rails runner` запускаются в терминале контейнера `rails` (Coolify → приложение → Terminal):

```sh
cd /app && bundle exec rails runner '<код>'
```

## 1. Почта

Без неё не приходят приглашения агентам и сброс пароля, а значит клиенту нельзя завести вход.

1. Выбрать почтовый сервис с SMTP. У Brevo, Resend, Mailjet есть бесплатные тарифы на сотни писем в день,
   на пилот хватит. **Если сервис просит карту или платный тариф, сначала согласовать с Науаном.**
2. В сервисе подтвердить домен `jeli.kz`: записи SPF и DKIM в Cloudflare (DNS only, без прокси).
3. В Coolify → Environment Variables заполнить (они уже прокинуты в `rails` и `sidekiq` в
   `docker-compose.coolify.yaml`):

   | Переменная | Значение |
   |---|---|
   | `SMTP_ADDRESS` | хост SMTP сервиса |
   | `SMTP_PORT` | `587` |
   | `SMTP_USERNAME`, `SMTP_PASSWORD` | из сервиса |
   | `SMTP_AUTHENTICATION` | `login` |
   | `SMTP_DOMAIN` | `jeli.kz` |
   | `MAILER_SENDER_EMAIL` | `Jeli <noreply@jeli.kz>` |

4. Передеплоить кнопкой (правка переменных сама деплой не запускает) и проверить:

   ```sh
   cd /app && bundle exec rails runner 'ActionMailer::Base.mail(from: ENV["MAILER_SENDER_EMAIL"], to: "СВОЙ_АДРЕС", subject: "Jeli: проверка почты", body: "Почта работает").deliver_now'
   ```

   Письмо должно прийти не в спам. Потом пригласить себя агентом через Settings → Agents и пройти
   установку пароля и сброс пароля.

## 2. Название Jeli вместо Chatwoot

Логотипы уже лежат в образе (`branding/public/brand-assets/`), но настройки установки в базе по
умолчанию указывают на стоковые файлы и слово «Chatwoot». Эти настройки закрыты в Super Admin, поэтому
ставятся командой. С `DISABLE_ENTERPRISE=true` их никто не перезаписывает.

```sh
cd /app && bundle exec rails runner '
{
  "INSTALLATION_NAME" => "Jeli",
  "BRAND_NAME" => "Jeli",
  "BRAND_URL" => "https://jeli.kz",
  "WIDGET_BRAND_URL" => "https://jeli.kz",
  "TERMS_URL" => "https://jeli.kz/terms/",
  "PRIVACY_URL" => "https://jeli.kz/privacy/",
  "LOGO" => "/brand-assets/jeli-logo.png",
  "LOGO_DARK" => "/brand-assets/jeli-logo-dark.png",
  "LOGO_THUMBNAIL" => "/brand-assets/jeli-logo-thumbnail.png",
  "DISPLAY_MANIFEST" => false
}.each do |name, value|
  config = InstallationConfig.find_or_initialize_by(name: name)
  config.value = value
  config.save!
end
GlobalConfig.clear_cache
puts InstallationConfig.where(name: %w[INSTALLATION_NAME BRAND_NAME LOGO DISPLAY_MANIFEST]).map { |c| [c.name, c.value] }.inspect
'
```

- `INSTALLATION_NAME` — заголовок вкладки, страница входа, панель.
- `BRAND_NAME`, `BRAND_URL`, `WIDGET_BRAND_URL` — письма и строка «работает на …» в виджете сайта.
- `DISPLAY_MANIFEST=false` убирает баннер «доступна новая версия» (он показывается только при `true`) и
  стоковые метаданные. Наши фавиконки и `manifest.json` из образа остаются.

Проверить в окне инкогнито: страница входа, вкладка браузера, письмо-приглашение, виджет на тестовой
странице. Если где-то осталось «Chatwoot», это строка в собранном фронтенде, её правит Шейхислам в
оверлее (`branding/public/vite`).

### Пункт Captain в боковой панели

По коду этой версии он скрыт сам: маршруты Captain разрешены только для установок Cloud и Enterprise
(`app/javascript/dashboard/routes/dashboard/captain/captain.routes.js`, `installationTypes`), а при
`DISABLE_ENTERPRISE=true` установка считается Community. Если пункт всё же виден, значит собранный
оверлей отличается от исходников, и это задача для фронтенда, не для настроек.

## 3. Резервная копия базы

Postgres поднят внутри compose, поэтому бэкапы баз Coolify его не видят. Нужна своя ежедневная задача.

1. Coolify → приложение → Scheduled Tasks → новая задача, контейнер `postgres`, раз в сутки (`0 3 * * *`):

   ```sh
   mkdir -p /var/lib/postgresql/data/backups && pg_dump -U postgres -Fc chatwoot > /var/lib/postgresql/data/backups/chatwoot-$(date +%u).dump
   ```

   Семь файлов по дням недели перезаписываются по кругу. Лежат в томе `postgres_data`, поэтому переживают
   передеплой; Postgres лишние файлы в своём каталоге не трогает. Аккуратнее отдельный том `/backups` в
   `docker-compose.coolify.yaml`, но правка манифеста запускает деплой с 2–4 минутами 503, так что это
   после пилота. Это копия на том же сервере: она спасает от ошибки в базе, но не от потери сервера.
2. Копия вне сервера: та же задача или отдельная копирует свежий файл в S3-совместимое хранилище
   (например, `rclone copy`). **Хранилище с картой или оплатой согласовать с Науаном.**
3. Проверить, что копия не пустая и читается:

   ```sh
   ls -lh /var/lib/postgresql/data/backups/ && pg_restore --list /var/lib/postgresql/data/backups/chatwoot-$(date +%u).dump | head
   ```

Вложения (`storage_data`) пока не копируем, это отложено на после старта пилота.

## 4. Кабинет клиента и проверка изоляции

1. Super Admin (`/super_admin`) → Accounts → New: название клиента, язык `ru`.
2. В этом кабинете пригласить админа клиента по почте (работает после пункта 1).
3. Проверка: войти тестовым агентом из другого кабинета и убедиться, что переписок клиента не видно ни в
   списке, ни по прямой ссылке `/app/accounts/<id клиента>/conversations/<номер>`.

## Проверка готовности

Все шесть пунктов из `jeli/pilot-readiness.md`, коротко:

1. Приглашение приходит, пароль ставится по ссылке, сброс работает.
2. На входе, во вкладке и в письмах написано Jeli.
3. В панели нет Captain и баннера обновления.
4. Есть непустая копия базы, лучше вне сервера.
5. Тестовый Telegram-бот: сообщение приходит, ответ возвращается.
6. Переписки одного кабинета не видны из другого.
