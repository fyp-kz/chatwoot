# stand 4 rails "$(cat branding/server/check_business/summary.rb)"
# Письма остаются в Mailpit, кабинеты и пользователи удаляются.
require 'net/http'
include ActiveSupport::Testing::TimeHelpers

RUN = SecureRandom.hex(4)
DAY = Jeli::DailySummary::ZONE.today
FROM = (DAY - 1).in_time_zone(Jeli::DailySummary::ZONE)
SECRET = 'СЕКРЕТНЫЙ ТЕКСТ'.freeze
# Пишут и другие процессы: повторный запрос не должен браться из кэша.
ActiveRecord::Base.connection.disable_query_cache!
$failed = 0
$users = []
$accounts = []

def check(name, got, want = true)
  $failed += 1 unless got == want
  puts "#{got == want ? 'ok  ' : 'FAIL'} #{name}#{" · #{got.inspect}, ждали #{want.inspect}" unless got == want}"
end

def wait_for(seconds = 60)
  (seconds * 2).times { (found = yield) ? (return found) : sleep(0.5) }
  nil
end

def user(account, name, role: :administrator, confirmed: true)
  record = User.new(name: name, email: "summary-#{RUN}-#{name}@example.com", password: "Aa1!#{SecureRandom.hex(12)}")
  confirmed ? record.skip_confirmation! : record.skip_confirmation_notification!
  record.save!
  $users << record
  AccountUser.create!(account: account, user: record, role: role)
  record
end

def account(name, attrs = {})
  record = Account.create!({ name: name, locale: 'ru' }.merge(attrs))
  $accounts << record
  widget = Channel::WebWidget.create!(account: record, website_url: 'https://example.com')
  [record, Inbox.create!(account: record, channel: widget, name: 'Сайт')]
end

def person(account, name)
  account.contacts.create!(name: name, email: "client-#{SecureRandom.hex(4)}@example.com", phone_number: "+7701#{rand(1_000_000..9_999_999)}")
end

def chat(inbox, contact)
  link = ContactInbox.create!(contact: contact, inbox: inbox, source_id: SecureRandom.uuid)
  Conversation.create!(account: inbox.account, inbox: inbox, contact: contact, contact_inbox: link)
end

def say(chat, at, type = :incoming, sender: nil, **attrs)
  sender ||= chat.contact if type == :incoming
  message = chat.messages.create!(account_id: chat.account_id, inbox_id: chat.inbox_id, message_type: type, content: SECRET,
                                  sender: sender, created_at: at, **attrs)
  chat.reload
  message
end

def letters(user)
  query = URI.encode_www_form(query: "to:#{user.email}")
  found = JSON.parse(Net::HTTP.get(URI("http://mailpit:8025/api/v1/search?#{query}")))['messages']
  found.map do |item|
    JSON.parse(Net::HTTP.get(URI("http://mailpit:8025/api/v1/message/#{item['ID']}")))
        .merge('raw' => Net::HTTP.get(URI("http://mailpit:8025/api/v1/message/#{item['ID']}/raw")))
  end
end

def web(method, path, body = nil)
  Net::HTTP.start('localhost', 3000) do |http|
    request = Net::HTTP.const_get(method).new(path)
    request.set_form_data(body) if body
    http.request(request)
  end
end

begin
  # Независимый счёт: последний ответ человека на диалог, без кода письма.
  sql = lambda do |id|
    ActiveRecord::Base.connection.select_one(<<~SQL).transform_values(&:to_i)
      WITH human AS (
        SELECT m.conversation_id, max(m.created_at) AS last FROM messages m
        LEFT JOIN users u ON u.id = m.sender_id AND m.sender_type = 'User'
        JOIN inboxes i ON i.id = m.inbox_id
        WHERE m.account_id = #{id} AND m.message_type = 1 AND m.private = false AND m.status <> 3
          AND COALESCE(m.content_attributes::text, '') NOT LIKE '%telegram_offline%'
          AND COALESCE(m.content_attributes::text, '') NOT LIKE '%automation_rule_id%' AND COALESCE(m.additional_attributes::text, '') NOT LIKE '%campaign_id%'
          AND (u.id IS NOT NULL OR m.content_attributes::text LIKE '%external_echo%'
               OR (i.channel_type = 'Channel::Telegram' AND m.sender_id IS NULL))
        GROUP BY 1
      ), closed AS (
        SELECT conversation_id, max(event_end_time) AS last FROM reporting_events
        WHERE account_id = #{id} AND name = 'conversation_resolved' GROUP BY 1
      ), incoming AS (
        SELECT c.id, c.contact_id, c.status, m.created_at, (m.created_at + interval '5 hours')::date AS day,
               COALESCE(human.last > m.created_at, false) AS answered, COALESCE(closed.last > m.created_at, false) AS closed
        FROM messages m JOIN conversations c ON c.id = m.conversation_id
        LEFT JOIN human ON human.conversation_id = c.id LEFT JOIN closed ON closed.conversation_id = c.id
        WHERE m.account_id = #{id} AND m.message_type = 0
      ), waits AS (
        SELECT contact_id, min(created_at) AS since FROM incoming WHERE status = 0 AND NOT answered AND NOT closed GROUP BY id, contact_id
      ), recent AS (
        SELECT DISTINCT contact_id FROM waits
        WHERE since BETWEEN (now() AT TIME ZONE 'UTC') - interval '7 days' AND (now() AT TIME ZONE 'UTC') - interval '1 hour'
      )
      SELECT (SELECT count(DISTINCT contact_id) FROM incoming WHERE day = '#{DAY - 1}') AS wrote,
             (SELECT count(DISTINCT contact_id) FROM incoming WHERE day = '#{DAY - 1}' AND answered) AS answered,
             (SELECT count(*) FROM recent) AS waiting,
             (SELECT count(DISTINCT contact_id) FROM waits WHERE since < (now() AT TIME ZONE 'UTC') - interval '7 days'
              AND contact_id NOT IN (SELECT contact_id FROM recent)) AS stale
    SQL
  end

  shop, site = account('Магазин «Ромашка»', internal_attributes: { 'jeli_business_preset' => { 'keys' => ['shop'] } })
  broken = user(shop, 'broken')
  broken.update_columns(email: '')
  owner = user(shop, 'owner')
  second = user(shop, 'second')
  silent = user(shop, 'silent')
  user(shop, 'new', confirmed: false)
  user(shop, 'agent', role: :agent)
  bot = AgentBot.create!(name: 'Бот', account: shop)
  telegram = Inbox.create!(account: shop, name: 'Telegram',
                           channel: Channel::Telegram.create!(account: shop, bot_token: "#{rand(10**8..10**9)}:summary"))
  now = Time.current
  hour = ->(value) { FROM + value.hours }
  expect = Hash.new(0)
  # Имя, время, попадает ли в «ответ получили», ждёт ли сейчас.
  add = lambda do |name, at, answered: false, waiting: false, &block|
    talk = chat(site, person(shop, name))
    message = say(talk, at)
    block&.call(talk, at)
    if (FROM...(FROM + 1.day)).cover?(message.created_at)
      expect[:wrote] += 1
      expect[:answered] += 1 if answered
    end
    expect[:waiting] += 1 if waiting
    talk
  end
  reply = ->(talk, at) { say(talk, at + 5.minutes, :outgoing, sender: owner) }

  add.call('Ответили', hour[10], answered: true, &reply)
  add.call("<img src=x onerror=alert(1)><b>Айгүл</b>\r\nBcc: evil@example.com", hour[1], waiting: true)
  add.call('Динара https://evil.com/pay +7 (701) 123-45-67', hour[2], waiting: true)
  add.call('+7 701 555 44 33', hour[3], waiting: true)
  add.call('Очень длинное имя покупателя, которое не помещается в строку письма', hour[4], waiting: true)
  add.call('Только приветствие', hour[5], waiting: true) { |talk, at| say(talk, at + 1.minute, :template) }
  add.call('Только заметка', hour[6], waiting: true) { |talk, at| say(talk, at + 1.minute, :outgoing, sender: owner, private: true) }
  add.call('Только правило', hour[7], waiting: true) do |talk, at|
    say(talk, at + 1.minute, :outgoing, content_attributes: { automation_rule_id: 1 })
  end
  add.call('Только бот', hour[8], waiting: true) { |talk, at| say(talk, at + 1.minute, :outgoing, sender: bot) }
  add.call('Только рассылка', hour[9], waiting: true) do |talk, at|
    say(talk, at + 1.minute, :outgoing, sender: owner, additional_attributes: { campaign_id: 1 })
  end
  add.call('Ответ не дошёл', hour[11], waiting: true) { |talk, at| reply.call(talk, at).update_columns(status: 3) }
  add.call('Ответ из приложения канала', hour[12], answered: true) do |talk, at|
    say(talk, at + 1.minute, :outgoing, content_attributes: { external_echo: true })
  end
  add.call('Написал после ответа', hour[13], answered: true, waiting: true) { |talk, at| reply.call(talk, at) && say(talk, at + 1.hour) }
  add.call('Последняя минута вчера', FROM + 1.day - 1.second) { |talk, _| talk.resolved! }
  add.call('Первая минута сегодня', FROM + 1.day + 1.minute, answered: true, &reply)
  add.call('Последняя минута позавчера', FROM - 1.second, answered: true, &reply)
  add.call('Первая секунда вчера', FROM, answered: true, &reply)
  closed = add.call('Закрыли без ответа', hour[14]) { |talk, _| talk.resolved! }
  add.call('Ждёт восемь дней', now - 8.days)
  add.call('Ждёт десять дней и снова написал вчера', now - 10.days) { |talk, _| say(talk, hour[12]) }
  expect[:wrote] += 1
  expect[:stale] = 2
  add.call('Ждёт полчаса', now - 30.minutes)
  add.call('В отложенных', hour[15]) { |talk, _| talk.snoozed! }

  # Старый вопрос закрыли, новый ждёт два часа: срок идёт от нового.
  reopened = add.call('Вернулся после закрытия', now - 3.days, waiting: true) { |talk, _| talk.resolved! }
  check('закрытия записаны', wait_for { ReportingEvent.where(account_id: shop.id, name: 'conversation_resolved').count == 3 })
  ReportingEvent.where(conversation_id: reopened.id).update_all(event_end_time: now - 2.days)
  fresh = say(reopened.reload, now - 125.minutes)
  expect[:wrote] += 1 if (FROM...(FROM + 1.day)).cover?(fresh.created_at)

  twice = person(shop, 'Два диалога, один ответ')
  reply.call(chat(site, twice).tap { |talk| say(talk, hour[16]) }, hour[16])
  say(chat(site, twice), hour[17])
  both = person(shop, 'Два диалога, оба ждут')
  2.times { |index| say(chat(site, both), hour[18] + index.minutes) }
  expect[:wrote] += 2
  expect[:answered] += 1
  expect[:waiting] += 2

  # Владелец ответил со своего телефона: настоящий путь Telegram Business.
  business = lambda do |id, from, at, chat: 555_001, **extra|
    data = { message_id: id, business_connection_id: 'summary', date: at.to_i, text: SECRET,
             from: { id: from, first_name: 'Ерлан' }, chat: { id: chat, first_name: 'Ерлан', type: 'private' }, **extra }
    Telegram::IncomingMessageService.new(inbox: telegram, params: { business_message: data }.with_indifferent_access).perform
    Message.unscoped.where(inbox_id: telegram.id, message_type: %i[incoming outgoing]).order(:id).last.tap { |item| item.update_columns(created_at: at) }
  end
  business.call(1, 555_001, hour[19])
  echo = business.call(2, 900_001, hour[19] + 10.minutes)
  check('ответ с телефона: исходящее без отправителя', [echo.message_type, echo.sender_type], ['outgoing', nil])
  check('waiting_since после ответа с телефона врёт', echo.conversation.reload.waiting_since.present?)
  expect[:wrote] += 1
  expect[:answered] += 1
  # Приветствие и автоответ самого Telegram приходят так же, но с is_from_offline.
  business.call(3, 555_002, hour[18], chat: 555_002)
  auto = business.call(4, 900_001, hour[18] + 1.second, chat: 555_002, is_from_offline: true)
  check('автоответ Telegram: исходящее без отправителя', [auto.message_type, auto.sender_type], ['outgoing', nil])
  expect[:wrote] += 1
  expect[:waiting] += 1

  # База: три способа счёта сходятся.
  summary = Jeli::DailySummary.new(shop, DAY)
  numbers = { wrote: summary.wrote, answered: summary.answered, waiting: summary.waiting.size, stale: summary.stale }
  check('числа письма и ожидание сценария', numbers, expect.slice(:wrote, :answered, :waiting, :stale))
  check('числа письма и независимый SQL', numbers.stringify_keys, sql.call(shop.id))
  check('срок после закрытия идёт от нового вопроса', summary.waiting.to_h { |(id, _), at| [id, at] }[reopened.contact_id].to_i, fresh.created_at.to_i)
  check('закрытый не ждёт', summary.waiting.none? { |(id, _), _| id == closed.contact_id })

  # Отписка до письма, затем четыре запуска сразу и ещё один после.
  Jeli::DailySummary.change(Account.find(shop.id)) { |state| state['off'] |= [silent.id] }
  4.times.map { Thread.new { ActiveRecord::Base.connection_pool.with_connection { Jeli::DailySummaryJob.perform_now(Account.find(shop.id)) } } }.each(&:join)
  Jeli::DailySummaryJob.perform_now(Account.find(shop.id))

  kazakh, kazakh_site = account('Гүлдер', custom_attributes: { 'signup_attribution' => { 'lang' => 'kk' } })
  kazakh_owner = user(kazakh, 'kazakh')
  ['Айгерім', 'Нұрлан', 'Мәдина Сәрсенқызы'].each_with_index { |name, index| say(chat(kazakh_site, person(kazakh, name)), hour[10 + (index * 3)]) }
  say(kazakh.conversations.order(:id).first, hour[11], :outgoing, sender: kazakh_owner)
  Jeli::DailySummaryJob.perform_now(Account.find(kazakh.id))

  calm, calm_site = account('Никто не ждёт')
  calm_owner = user(calm, 'calm')
  chat(calm_site, person(calm, 'Один')).tap { |talk| say(talk, hour[10]) && say(talk, hour[11], :outgoing, sender: calm_owner) }
  Jeli::DailySummaryJob.perform_now(Account.find(calm.id))

  old, old_site = account('Старый вопрос')
  old_owner = user(old, 'old')
  old_chat = chat(old_site, person(old, 'Давно ждёт')).tap { |talk| say(talk, now - 10.days) && say(talk, hour[19]) }
  Jeli::DailySummaryJob.perform_now(Account.find(old.id))

  empty, empty_site = account('Пусто')
  empty_owner = user(empty, 'empty')
  chat(empty_site, person(empty, 'Давно')).tap { |talk| say(talk, now - 3.days) && say(talk, now - 2.days, :outgoing, sender: empty_owner) }
  Jeli::DailySummaryJob.perform_now(Account.find(empty.id))
  check('пустой день: отметки нет', Account.find(empty.id).internal_attributes, {})

  check('письма дошли, пустой адрес не помешал', wait_for { [owner, second, kazakh_owner, calm_owner, old_owner].all? { |item| letters(item).any? } })
  sleep 5
  check('по одному письму после пяти запусков', [owner, second].map { |item| letters(item).size }, [1, 1])
  check('отписанный, новый, сотрудник и пустой день без писем',
        $users.reject { |item| [broken, owner, second, kazakh_owner, calm_owner, old_owner].include?(item) }.sum { |item| letters(item).size }, 0)
  # Сбой почты: пустой адрес роняет отправку в настоящей очереди. Отметка снята, следующий запуск шлёт письмо.
  sent = -> { Jeli::DailySummary.state(Account.find(shop.id))['sent'].keys.map(&:to_i).sort }
  check('после сбоя отметка снята только у него', wait_for { sent.call == [owner.id, second.id].sort } || sent.call)
  broken.update_columns(email: "summary-#{RUN}-repaired@example.com")
  2.times { Jeli::DailySummaryJob.perform_now(Account.find(shop.id)) }
  wait_for { letters(broken).any? }
  sleep 3
  check('после сбоя письмо пришло один раз, соседям не повторилось', [broken, owner, second].map { |item| letters(item).size }, [1, 1, 1])
  check('чужой ключ цел', Account.find(shop.id).internal_attributes['jeli_business_preset'], { 'keys' => ['shop'] })

  letter = letters(owner).first
  text = Nokogiri::HTML(letter['HTML']).tap { |page| page.css('style').remove }.text.squish
  puts "     #{letter['Subject']}", "     #{text}"
  check('тема', letter['Subject'], "Вчера написали #{expect[:wrote]} #{expect[:wrote].between?(22, 24) ? 'человека' : 'человек'}, ждут ответа #{expect[:waiting]}")
  check('числа в тексте', [text[/Получили ответ: (\d+)/, 1], text[/дольше часа: (\d+)/, 1], text[/ещё (\d+)/, 1]].map(&:to_i),
        [expect[:answered], expect[:waiting], expect[:waiting] - 10])
  rows = Nokogiri::HTML(letter['HTML']).css('table table table tr')
  check('десять строк, первый ждёт дольше всех', [rows.size, rows.first.text.include?('Айгүл')], [10, true])
  check('ссылка на диалог', rows.first.at('a')['href'].match?(%r{\A#{Regexp.escape(ENV.fetch('FRONTEND_URL'))}/app/accounts/#{shop.id}/conversations/\d+\z}))
  button = ->(item) { Nokogiri::HTML(letters(item).first['HTML']).at('a.button')['href'] }
  check('кнопка открывает того, кто ждёт дольше всех', button.call(owner), rows.first.at('a')['href'])
  check('HTML имени не ожил', [letter['HTML'].include?('<img'), letter['HTML'].include?('<b>'), letter['HTML'].include?('&lt;img')], [false, false, true])
  check('имена без ссылок, почты и телефонов', text.match?(%r{://|evil\.com|evil@|\d{3}-\d{2}|555 44|example\.com}), false)
  check('номер вместо имени скрыт', text.include?('Без имени'))
  check('нет текста сообщений, контактов и чужой марки',
        ([SECRET, 'chatwoot'] + shop.contacts.flat_map { |item| [item.email, item.phone_number] }.compact)
          .select { |word| (letter['HTML'] + letter['Subject'] + letter['raw'].sub(/^Received:.*?(?=^\S)/m, '')).downcase.include?(word.downcase) }, [])

  letter = letters(kazakh_owner).first
  puts "     #{letter['Subject']}", "     #{Nokogiri::HTML(letter['HTML']).tap { |page| page.css('style').remove }.text.squish}"
  check('казахская тема', letter['Subject'], 'Кеше 3 адам жазды, 2 адам жауап күтіп отыр')
  check('в казахском письме нет русского', letter['HTML'].match?(/Вчера|ответ|письм|час[аов ]/i), false)
  check('тема, когда никто не ждёт', letters(calm_owner).first['Subject'], 'Вчера написал 1 человек, ответ получил 1')

  check('никто не ждёт: кнопка в кабинет', button.call(calm_owner).end_with?("/app/accounts/#{calm.id}/dashboard"))
  text = Nokogiri::HTML(letters(old_owner).first['HTML']).text.squish
  check('ждёт дольше недели: письмо не говорит «никто не ждёт»', [text.include?('никто не ждёт'), text[/больше недели: (\d+)/, 1]], [false, '1'])
  check('ждёт дольше недели: кнопка в его диалог', button.call(old_owner).end_with?("/conversations/#{old_chat.display_id}"))

  forms = [1, 2, 5, 11, 12, 21, 22, 25, 111].map { |count| summary.send(:plural, count, 'человек', 'человека', 'человек') }
  check('русские окончания', forms, %w[человек человека человек человек человек человек человека человек человек])
  check('срок словами', [90.minutes, 21.hours, 26.hours, 6.days + 23.hours].map { |time| summary.send(:duration, time) },
        ['1 час', '21 час', '1 день 2 часа', '6 дней 23 часа'])

  # Отписка из письма без входа.
  raw = letters(owner).first['raw'].gsub(/\r?\n[ \t]+/, ' ')
  path = URI(raw[/^List-Unsubscribe: *<([^>]+)>/i, 1]).path
  check('отписка одной кнопкой почты', raw.match?(/^List-Unsubscribe-Post: List-Unsubscribe=One-Click\r?$/i))
  off = -> { Jeli::DailySummary.state(Account.find(shop.id))['off'].include?(owner.id) }
  page = web(:Get, path)
  check('открытие ничего не меняет', [page.code, page.body.force_encoding('UTF-8').include?('Отключить письма'), off.call], ['200', true, false])
  page = web(:Post, path, 'List-Unsubscribe' => 'One-Click')
  check('POST без cookie отключает', [page.code, page.body.force_encoding('UTF-8').include?('Включить снова'), off.call], ['200', true, true])
  check('POST включает обратно', [web(:Post, path, 'on' => '1').code, off.call], ['200', false])
  bad = [web(:Get, "#{path}x"), web(:Post, '/jeli/letters/abc.def'), web(:Get, "/jeli/letters/#{owner.account_users.first.signed_id}")]
  check('чужая подпись: вежливый 404', bad.map { |item| [item.code, item.body.force_encoding('UTF-8').include?('Ссылка не работает')] }, [['404', true]] * 3)
  check('соседний администратор не задет', Jeli::DailySummary.state(Account.find(shop.id))['off'], [silent.id])

  # Расписание: только с переменной и только в 9–12 по Казахстану. Настоящую раздачу не запускаем.
  calls = []
  Jeli::DailySummaryJob.define_singleton_method(:perform_later) { |*args| calls << args.first }
  hourly = lambda do |local, flag|
    calls.clear
    ENV['JELI_DAILY_SUMMARY'] = flag
    travel_to(DAY.in_time_zone(Jeli::DailySummary::ZONE) + local) { Internal::TriggerHourlyScheduledItemsJob.new.perform }
    calls.size
  end
  check('часы запуска', [8.hours + 59.minutes, 9.hours, 12.hours + 59.minutes, 13.hours].map { |time| hourly.call(time, 'true') }, [0, 1, 1, 0])
  check('без переменной не запускается', [hourly.call(10.hours, nil), hourly.call(10.hours, 'false')], [0, 0])
  calls.clear
  calm.update!(status: :suspended)
  Jeli::DailySummaryJob.new.perform
  check('раздача: все активные, без остановленных', calls.map(&:id).sort, Account.active.ids.sort)
  check('остановленный не в раздаче', calls.exclude?(calm))
ensure
  $accounts.each { |item| DeleteObjectJob.perform_now(item) }
  $users.each { |item| DeleteObjectJob.perform_now(item) }
  check('убрано за собой', [Account.where(id: $accounts), User.where(id: $users)].sum(&:count), 0)
  puts "адреса писем: summary-#{RUN}-*", $! ? "ПРЕРВАНО: #{$!.message}" : "ОШИБОК: #{$failed}"
end
exit($failed.zero? ? 0 : 1)
