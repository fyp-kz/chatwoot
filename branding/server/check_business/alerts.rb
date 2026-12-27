# Владелец и сотрудники узнают о каждом сообщении клиента: настройки, уведомления, письма. Запуск: ci.sh alerts
# Живой путь стенда: Telegram -> Sidekiq -> Mailpit. Свои кабинеты, бота и журнал в базе в конце удаляет.
require 'net/http'
Rails.logger.level = :fatal

RUN = SecureRandom.hex(4)
TYPES = Notification.notification_types.invert
NEW_PUSH = %i[push_assigned_conversation_new_message push_conversation_assignment push_conversation_creation push_conversation_mention
              push_participating_conversation_new_message].freeze
NEW_EMAIL = %i[email_conversation_creation email_conversation_mention].freeze
STOCK = [[:push_conversation_assignment], [:email_conversation_assignment]].freeze
DB = ActiveRecord::Base.connection
DB.disable_query_cache!
$failures = 0
$accounts = []
$users = []
$online = []

def check(name, got, want = true)
  $failures += 1 unless got == want
  puts "#{got == want ? 'ok  ' : 'FAIL'} #{name}#{" · #{got.inspect}, ждали #{want.inspect}" unless got == want}"
end

def new_user(name)
  user = User.new(name: name, email: "alerts-#{RUN}-#{$users.size}@example.com", password: "Aa1!#{SecureRandom.hex(12)}")
  user.skip_confirmation!
  user.save!
  $users << user
  user
end

def new_account(name = 'Ромашка', **attrs)
  Account.create!(name: name, locale: 'ru', **attrs).tap { |account| $accounts << account }
end

def join(account, name, role = :administrator)
  new_user(name).tap { |user| AccountUser.create!(account: account, user: user, role: role) }
end

def invite(account, owner, name)
  email = "alerts-#{RUN}-#{$users.size}@example.com"
  user = AgentBuilder.new(email: email, name: name, inviter: owner, account: account).perform
  user.confirm
  $users << user
  user
end

def preset(account, **options)
  raise 'apply' unless Jeli::BusinessPreset.apply(account: account, key: 'shop', **options)
end

def flags(account, user)
  setting = NotificationSetting.find_by!(account_id: account.id, user_id: user.id)
  [setting.selected_push_flags.sort, setting.selected_email_flags.sort]
end

def bot(account)
  token = "#{SecureRandom.random_number(10**9) + 10**9}:alerts"
  Inbox.create!(account: account, name: 'Telegram', channel: Channel::Telegram.create!(account: account, bot_token: token))
end

def post(url, body)
  answer = Net::HTTP.post(URI(url), body.to_json, 'Content-Type' => 'application/json')
  raise "#{url}: #{answer.code}" unless answer.is_a?(Net::HTTPSuccess)
end

# Очереди пусты три секунды подряд: всё, что должно было случиться, случилось.
def settle
  calm = 0
  240.times do
    calm = Sidekiq::Queue.all.sum(&:size).zero? ? calm + 1 : 0
    return if calm == 6

    sleep 0.5
  end
  raise 'очередь не пустеет'
end

# Клиент пишет в Telegram стенда. Отдаёт сохранённое сообщение.
def tg(inbox, chat, text = nil, wait: true, **extra)
  post('http://telegram:8200/push', { token: inbox.channel.bot_token, chat_id: chat, text: text, **extra }.compact)
  return unless wait

  settle
  last_message(inbox, :incoming)
end

# Владелец ответил со своего телефона: Telegram Business присылает исходящее без отправителя.
def echo(inbox, chat, text)
  data = { message_id: rand(10**6..10**8), date: Time.now.to_i, business_connection_id: 'alerts', text: text,
           from: { id: 900_001, first_name: 'Owner', is_bot: false }, chat: { id: chat, first_name: 'Dana', type: 'private' } }
  post("http://localhost:3000/webhooks/telegram/#{inbox.channel.bot_token}", { update_id: rand(10**6..10**8), business_message: data })
  settle
  last_message(inbox, :outgoing).tap { |message| raise 'это не эхо' unless message.sender.nil? && message.content == text }
end

def last_message(inbox, type)
  Message.unscoped.where(inbox_id: inbox.id, message_type: type).order(:id).last
end

# Всё, что создано, вместе с тем, что сток сразу убрал как повтор: [[кто, тип]]
def notices(message)
  rows = DB.select_rows(<<~SQL)
    SELECT user_id, type, id FROM jeli_alerts_check WHERE conversation_id = #{message.conversation_id}
      AND id > #{$seen.to_i} ORDER BY user_id, id
  SQL
  $seen = DB.select_value('SELECT max(id) FROM jeli_alerts_check').to_i
  rows.map { |user_id, type, _| [User.find(user_id).name, TYPES[type]] }
end

def all(type, *names)
  names.map { |name| [name, type] }
end

def letters(user)
  query = URI.encode_www_form(query: "to:#{user.email}")
  JSON.parse(Net::HTTP.get(URI("http://mailpit:8025/api/v1/search?#{query}")))['messages'].filter_map do |item|
    letter = JSON.parse(Net::HTTP.get(URI("http://mailpit:8025/api/v1/message/#{item['ID']}")))
    letter if letter['HTML'].include?('/conversations/') # без писем-приглашений
  end
end

def subjects(user)
  letters(user).pluck('Subject')
end

def words(letter)
  Nokogiri::HTML(letter['HTML']).tap { |page| page.css('style, title').remove && page.css('br').each { |br| br.replace(' ') } }.text.squish
end

def links(letter)
  Nokogiri::HTML(letter['HTML']).css('a').pluck('href')
end

def api(user, verb, path, params)
  session = ActionDispatch::Integration::Session.new(Rails.application)
  session.host! URI(ENV.fetch('FRONTEND_URL')).authority
  session.public_send(verb, "/api/v1/accounts/#{path}", params: params, as: :json, headers: { api_access_token: user.access_token.token })
  raise "#{verb} #{path}: #{session.response.status} #{session.response.body}" unless session.response.successful?
end

# Сток раздаёт тому, кто пришёл, сначала старые диалоги, не больше пяти за пять минут.
def come_online(account, user, inbox)
  Conversation.where(inbox_id: inbox.id).update_all(status: :resolved)
  $online.replace([[account.id, user.id]])
  OnlineStatusTracker.set_status(account.id, user.id, 'online')
  sleep 4
end

# Стоковая раздача ставится в очередь до сохранения диалога и иногда его не застаёт: тогда повторяем её сами.
def tg_online(inbox, chat, text)
  message = tg(inbox, chat, text)
  return message if assignee(message)

  AutoAssignment::AssignmentJob.perform_later(inbox_id: inbox.id)
  settle
  message
end

def assignee(message)
  message.conversation.reload.assignee&.name
end

def letter_key(message, user)
  "jeli_alert_letter:#{message.conversation_id}:#{user.id}"
end

begin
  DB.execute(<<~SQL)
    CREATE TABLE jeli_alerts_check (id bigint, user_id bigint, type int, conversation_id bigint, message_id bigint);
    CREATE FUNCTION jeli_alerts_check() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN
      INSERT INTO jeli_alerts_check VALUES (NEW.id, NEW.user_id, NEW.notification_type, NEW.primary_actor_id,
        CASE WHEN NEW.secondary_actor_type = 'Message' THEN NEW.secondary_actor_id END);
      RETURN NEW; END $$;
    CREATE TRIGGER jeli_alerts_check AFTER INSERT ON notifications FOR EACH ROW EXECUTE FUNCTION jeli_alerts_check();
  SQL
  presence = Thread.new do
    loop do
      $online.each { |account_id, user_id| OnlineStatusTracker.update_presence(account_id, 'User', user_id) }
      sleep 3
    end
  end

  puts '— настройки'
  account = new_account
  owner = join(account, 'owner')
  check 'до набора: как в стоке', flags(account, owner), STOCK
  preset(account)
  check 'набор после человека: новые настройки', flags(account, owner), [NEW_PUSH, NEW_EMAIL]

  inside = nested = nil
  ActiveRecord::Base.transaction do
    inside = new_account
    nested = join(inside, 'nested')
    raise 'настройка уже есть' if NotificationSetting.exists?(user_id: nested.id)

    preset(inside)
  end
  check 'набор внутри общей транзакции, настройка позже него', flags(inside, nested), [NEW_PUSH, NEW_EMAIL]

  worker = invite(account, owner, 'worker')
  check 'приглашённый позже', flags(account, worker), [NEW_PUSH, NEW_EMAIL]

  raced = Array.new(12) do
    target = new_account
    user = new_user('raced')
    [-> { AccountUser.create!(account: target, user: user, role: :agent) }, -> { preset(Account.find(target.id)) }].shuffle.map do |step|
      Thread.new { ActiveRecord::Base.connection_pool.with_connection { sleep rand * 0.02; step.call } }
    end.each(&:join)
    flags(target, user)
  end
  check 'набор и вход человека одновременно, 12 раз', raced.uniq, [[NEW_PUSH, NEW_EMAIL]]

  picky = invite(account, owner, 'picky')
  back = invite(account, owner, 'back')
  choose = ->(user, push, email) { api(user, :patch, "#{account.id}/notification_settings", { notification_settings: { selected_push_flags: push, selected_email_flags: email } }) }
  choose[picky, ['push_conversation_mention'], []]
  choose[back, [], []]
  choose[back, *STOCK]
  before_preset = new_account
  early = join(before_preset, 'early')
  api(early, :patch, "#{before_preset.id}/notification_settings", { notification_settings: { selected_push_flags: [], selected_email_flags: [] } })
  api(early, :patch, "#{before_preset.id}/notification_settings", { notification_settings: { selected_push_flags: STOCK[0], selected_email_flags: STOCK[1] } })
  preset(before_preset)
  shop = bot(account)
  2.times { preset(account, inbox: shop) }
  Jeli::BusinessPreset.apply(account: account, key: 'beauty')
  check 'своё не тронуто', flags(account, picky), [[:push_conversation_mention], []]
  check 'своё совпало со стоком: тоже не тронуто', [flags(account, back), flags(before_preset, early)], [STOCK, STOCK]
  [picky, back].each { |user| choose[user, [], []] }
  shop.reload
  settle

  puts '— вечер, в кабинете никого'
  first = tg(shop, 1001, "Сколько стоит <b>букет</b>?\nИ доставка")
  check 'новый клиент: всем «новый диалог», по одному', notices(first), all('conversation_creation', 'owner', 'worker')
  check 'по одному письму, тема без текста', [owner, worker].map { |user| subjects(user) }, [['Новое сообщение: Dana']] * 2
  check 'выключившим всё писем нет', [picky, back].flat_map { |user| subjects(user) }, []
  if (letter = letters(owner).first)
    base = "#{ENV.fetch('FRONTEND_URL')}/app/accounts/#{account.id}"
    check 'кнопка ведёт в этот диалог, ссылка внизу в настройки', links(letter), ["#{base}/conversations/#{first.conversation.display_id}", "#{base}/profile/settings"]
    check 'в письме имя и текст клиента, разметка экранирована', words(letter).include?('Dana Сколько стоит <b>букет</b>? И доставка')
    check 'ни номера, ни чужого имени, ни английского', words(letter).match?(/#\d|chatwoot|\bhi\b|click/i) || letter['HTML'].match?(/chatwoot/i), false
  end

  again = tg(shop, 1001, 'Вы работаете?')
  check 'тот же диалог', again.conversation_id, first.conversation_id
  check 'пишет снова, ответственного нет: пуш каждому', notices(again), all('participating_conversation_new_message', 'owner', 'worker')
  check 'второго письма нет', [owner, worker].map { |user| letters(user).size }, [1, 1]
  notice = Notification.where(user_id: owner.id).order(:id).last
  payload = notice && I18n.with_locale(:en) { Notification::PushNotificationService.new(notification: notice).send(:fcm_notification) }
  check 'пуш по-русски и из английской очереди', payload, { title: 'Новое сообщение', body: 'Dana: Вы работаете?' }

  photo = tg(shop, 1002, type: 'photo')
  check 'фото без текста: сообщение с файлом', [photo.content.blank?, photo.attachments.size], [true, 1]
  check 'фото от нового клиента: «новый диалог»', notices(photo), all('conversation_creation', 'owner', 'worker')
  notice = Notification.where(user_id: owner.id).order(:id).last
  check 'пуш о фото', notice && I18n.with_locale(:en) { [notice.push_message_title, notice.push_message_body] }, ['Новый диалог · Telegram', 'Dana: Вложение']
  check 'письмо о фото', letters(owner).first&.then { |item| words(item).include?('Dana Фото') } && letters(owner).size, 2

  puts '— личный Telegram владельца'
  friend = tg(shop, 2001, 'Привет', type: 'business_message', business_connection_id: 'alerts')
  check 'друг написал: как любой клиент', notices(friend), all('conversation_creation', 'owner', 'worker')
  check 'владелец ответил с телефона: тишина', notices(echo(shop, 2001, 'Привет!')), []
  friend = tg(shop, 2001, 'Как дела', type: 'business_message', business_connection_id: 'alerts')
  check 'друг пишет снова', notices(friend), all('participating_conversation_new_message', 'owner', 'worker')
  check 'владелец написал первым: тишина', notices(echo(shop, 2002, 'Добрый день')), []
  friend = tg(shop, 2002, 'Здравствуйте', type: 'business_message', business_connection_id: 'alerts')
  check 'ему ответили: «новый диалог»', notices(friend), all('conversation_creation', 'owner', 'worker')

  puts '— письма не чаще раза в час'
  choose[owner, NEW_PUSH, NEW_EMAIL + [:email_participating_conversation_new_message]]
  hourly = tg(shop, 3001, 'Раз')
  sent = letters(owner).size
  tg(shop, 3001, 'Два')
  tg(shop, 3001, 'Три')
  check 'три сообщения подряд: письмо одно', letters(owner).size, sent
  check 'отметка живёт час', Redis::Alfred.with { |redis| redis.ttl(letter_key(hourly, owner)) }.between?(3000, 3600)
  Redis::Alfred.delete(letter_key(hourly, owner))
  tg(shop, 3001, 'Через час')
  check 'через час следующее письмо', letters(owner).size, sent + 1
  check 'другой диалог не ждёт', tg(shop, 3002, 'Я другой') && letters(owner).size, sent + 2
  choose[owner, NEW_PUSH, NEW_EMAIL]
  notices(hourly)

  puts '— владелец в кабинете'
  come_online(account, owner, shop)
  sent = [owner, worker].map { |user| letters(user).size }
  online = tg_online(shop, 4001, 'Есть кто?')
  check 'диалог достался тому, кто на месте', assignee(online), 'owner'
  check 'об одном сообщении одно уведомление', notices(online), all('conversation_creation', 'owner', 'worker')
  check 'владельцу писем нет, сотруднику есть', [owner, worker].map { |user| letters(user).size }, [sent[0], sent[1] + 1]
  online = tg(shop, 4001, 'Жду')
  check 'дальше ответственному и остальным', notices(online),
        all('assigned_conversation_new_message', 'owner') + all('participating_conversation_new_message', 'worker')
  8.times { |index| tg(shop, 4100 + index, 'Поток', wait: false) }
  settle
  flood = Message.where(inbox_id: shop.id, content: 'Поток', message_type: :incoming).to_a
  counts = DB.select_rows("SELECT message_id, user_id, count(*) FROM jeli_alerts_check WHERE conversation_id IN (#{flood.map(&:conversation_id).join(',')}) GROUP BY 1, 2")
  check 'восемь клиентов сразу: каждому по одному о каждом', [flood.size, counts.size, counts.map(&:last).uniq], [8, 16, [1]]
  $online.clear
  sleep 21

  puts '— передача и упоминание'
  late = tg(shop, 5001, 'Помогите')
  notices(late)
  api(owner, :post, "#{account.id}/conversations/#{late.conversation.display_id}/assignments", { assignee_id: worker.id })
  settle
  check 'владелец передал диалог: уведомление есть', notices(late), all('conversation_assignment', 'worker')
  Redis::Alfred.delete(letter_key(late, owner))
  note = "[@owner](mention://user/#{owner.id}/owner) глянь <i>сюда</i>"
  api(worker, :post, "#{account.id}/conversations/#{late.conversation.display_id}/messages", { content: note, private: true })
  settle
  check 'упоминание', notices(late), all('conversation_mention', 'owner')
  letter = letters(owner).first || { 'HTML' => '' }
  check 'письмо об упоминании', [letter['Subject'], words(letter).include?('worker @owner глянь <i>сюда</i>'), words(letter).include?('Dana Помогите')],
        ['Вас упомянули в диалоге: Dana', true, true]
  twice = tg(shop, 5002, 'Ещё раз')
  notices(twice)
  Array.new(4) { Thread.new { ActiveRecord::Base.connection_pool.with_connection { NotificationListener.instance.message_created(Events::Base.new('message.created', Time.zone.now, message: Message.find(twice.id))) } } }.each(&:join)
  settle
  check 'та же задача ещё четыре раза: без повторов', notices(twice), []

  puts '— ответственный потерял доступ к каналу'
  gone = invite(account, owner, 'gone')
  left = tg(shop, 5003, 'Раз')
  left.conversation.update!(assignee: gone)
  shop.remove_members([gone.id])
  settle
  notices(left)
  left = tg(shop, 5003, 'Два')
  check 'диалог всё ещё на нём, но узнают остальные', [assignee(left), notices(left)],
        ['gone', all('participating_conversation_new_message', 'owner', 'worker')]
  account.account_users.find_by!(user: gone).destroy!
  settle

  puts '— клиент известен только номером'
  box = Inbox.create!(account: account, name: 'WhatsApp', channel: Channel::Api.create!(account: account))
  preset(account, inbox: box)
  contact = Contact.create!(account: account, name: '+77011234567', phone_number: '+77011234567')
  chat = Conversation.create!(account: account, inbox: box, contact: contact,
                              contact_inbox: ContactInbox.create!(contact: contact, inbox: box, source_id: 'wa1'))
  chat.messages.create!(account: account, inbox: box, message_type: :incoming, sender: contact, content: 'Есть 42 размер?')
  settle
  letter = letters(owner).first
  check 'номер вместо имени в теме и письме', [letter['Subject'], words(letter).include?('+77011234567 Есть 42 размер?')],
        ['Новое сообщение: +77011234567', true]

  puts '— кнопка письма у того, кто не вошёл'
  door = lambda do |path, headers = {}|
    http = ActionDispatch::Integration::Session.new(Rails.application)
    http.host! URI(ENV.fetch('FRONTEND_URL')).authority
    http.get(path, headers: headers)
    [http.response.status, http.response.location&.then { |place| URI(place).request_uri }]
  end
  place = "/app/accounts/#{account.id}/conversations/#{chat.display_id}"
  check 'сначала вход, диалог запомнен', door[place], [302, "/app/login?sso_account_id=#{account.id}&sso_conversation_id=#{chat.display_id}"]
  check 'вошедшему сразу диалог', door[place, { 'Cookie' => 'cw_d_session_info=1' }], [200, nil]
  check 'другие страницы как в стоке', [door["/app/accounts/#{account.id}/dashboard"], door['/app/login']], [[200, nil]] * 2

  puts '— сбой настроек не ломает набор и приглашение'
  real = Jeli::BusinessPresetAlerts.method(:adopt)
  Jeli::BusinessPresetAlerts.define_singleton_method(:adopt) { |_| raise 'сломано' }
  check 'ошибка в коде: набор применён', Jeli::BusinessPreset.apply(account: new_account('Сбой'), key: 'shop')
  Jeli::BusinessPresetAlerts.define_singleton_method(:adopt, real)
  broken = new_account('Сбой в базе')
  join(broken, 'broken')
  DB.execute(<<~SQL)
    CREATE FUNCTION jeli_alerts_bang() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'bang'; END $$;
    CREATE TRIGGER jeli_alerts_bang BEFORE UPDATE ON notification_settings FOR EACH ROW EXECUTE FUNCTION jeli_alerts_bang();
  SQL
  applied = ActiveRecord::Base.transaction do
    Jeli::BusinessPreset.apply(account: broken, key: 'shop').tap { broken.update!(name: 'После набора') }
  end
  check 'ошибка базы: чужая транзакция цела', [applied, broken.reload.name, Jeli::BusinessPresetAlerts.on?(broken)], [true, 'После набора', true]
  late_guest = invite(broken, broken.users.first, 'guest')
  check 'ошибка базы: приглашение проходит', flags(broken, late_guest), STOCK
  DB.execute('DROP TRIGGER jeli_alerts_bang ON notification_settings')
  preset(broken)
  check 'следующий вызов набора донастраивает', flags(broken, late_guest), [NEW_PUSH, NEW_EMAIL]

  puts '— сбой уведомления не повторяет автоответ клиенту'
  account.automation_rules.create!(name: 'авто', event_name: 'message_created', active: true,
                                   conditions: [{ attribute_key: 'content', filter_operator: 'contains', values: ['сбой'], custom_attribute_type: '' }],
                                   actions: [{ action_name: 'send_message', action_params: ['Автоответ'] }])
  DB.execute('CREATE TRIGGER jeli_alerts_bang BEFORE INSERT ON notifications FOR EACH ROW EXECUTE FUNCTION jeli_alerts_bang()')
  failed = tg(shop, 5004, 'сбой')
  DB.execute('DROP TRIGGER jeli_alerts_bang ON notifications')
  check 'пока сломано, никто не узнал', notices(failed), []
  Sidekiq::RetrySet.new.each(&:retry)
  settle
  check 'повтор доставил каждому по одному', notices(failed), all('conversation_creation', 'owner', 'worker')
  check 'автоответ клиенту один', failed.conversation.messages.where(content: 'Автоответ').count, 1

  puts '— только «мне назначен диалог»'
  choose[picky, ['push_conversation_assignment'], []]
  come_online(account, picky, shop)
  own = tg_online(shop, 5101, 'Кому?')
  check 'автоматически назначенный узнаёт своим видом уведомления', [assignee(own), notices(own)],
        ['picky', all('conversation_creation', 'owner', 'worker') + all('conversation_assignment', 'picky')]
  $online.clear

  puts '— казахский'
  kazakh = new_account('Гүлдер', custom_attributes: { 'signup_attribution' => { 'lang' => 'kk' } })
  aigerim = join(kazakh, 'Әйгерім')
  preset(kazakh)
  gulder = bot(kazakh)
  preset(kazakh, inbox: gulder)
  tg(gulder, 1, 'Бағасы қанша?')
  check 'тема и кнопка', [subjects(aigerim), letters(aigerim).any? && words(letters(aigerim).first).include?('Диалогты ашу')], [['Жаңа хабарлама: Dana'], true]

  puts '— кабинет без набора'
  old = new_account('Старый клиент')
  keeper, helper = %w[keeper helper].map { |name| join(old, name) }
  plain = bot(old)
  plain.add_members([keeper.id, helper.id])
  settle
  check 'настройки стоковые', [flags(old, keeper), flags(old, helper)], [STOCK, STOCK]
  message = tg(plain, 1, 'Раз')
  check 'новый клиент: как в стоке, никому', notices(message), []
  check 'пишет снова: как в стоке, никому', notices(tg(plain, 1, 'Два')), []
  api(keeper, :post, "#{old.id}/conversations/#{message.conversation.display_id}/assignments", { assignee_id: helper.id })
  settle
  check 'назначили: одно уведомление', notices(message), all('conversation_assignment', 'helper')
  check 'письмо о назначении по-русски', subjects(helper), ['Вам передали диалог: Dana']
  check 'сообщение ответственному', notices(tg(plain, 1, 'Три')), all('assigned_conversation_new_message', 'helper')
  check 'эхо владельца: как в стоке, ответственному', notices(echo(plain, 1, 'Ответ')), all('assigned_conversation_new_message', 'helper')
  setting = NotificationSetting.find_by!(account_id: old.id, user_id: keeper.id)
  setting.update!(selected_push_flags: [:push_conversation_creation], selected_email_flags: [:email_conversation_creation, :email_assigned_conversation_new_message])
  come_online(old, keeper, plain)
  message = tg_online(plain, 2, 'Новый')
  # Третье, о сообщении, зависит от того, успело ли назначение раньше него.
  check 'на месте, сток: «новый диалог» и назначение отдельно',
        notices(message).sort - all('assigned_conversation_new_message', 'keeper'),
        all('conversation_assignment', 'keeper') + all('conversation_creation', 'keeper')
  check 'сток: письмо о новом диалоге приходит и тому, кто на месте', subjects(keeper), ['Новое сообщение: Dana']
  $online.clear
ensure
  presence&.kill
  settle rescue nil
  $accounts.each { |item| Account.find_by(id: item.id)&.inboxes&.each(&:destroy!) }
  $accounts.each { |item| Account.find_by(id: item.id)&.destroy! }
  $users.each { |item| User.find_by(id: item.id)&.destroy! }
  DB.execute('DROP TRIGGER IF EXISTS jeli_alerts_check ON notifications; DROP FUNCTION IF EXISTS jeli_alerts_check(); DROP TABLE IF EXISTS jeli_alerts_check;
              DROP FUNCTION IF EXISTS jeli_alerts_bang() CASCADE')
end
puts "провалов: #{$failures}"
raise "Уведомления: провалов #{$failures}" if $failures.positive?
