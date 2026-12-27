# Приглашённый сотрудник сразу видит диалоги, переименованная категория живёт дальше в правилах, макросах и папках.
# Запуск: ci.sh team. Создаёт свои кабинеты, в конце удаляет их.
require 'net/http'
Rails.logger.level = :fatal

RUN = SecureRandom.hex(4)
$failures = 0
$accounts = []
$users = []

def check(name, passed)
  $failures += 1 unless passed
  puts "#{passed ? 'ok  ' : 'FAIL'} #{name}"
end

def email
  "team-#{RUN}-#{SecureRandom.hex(3)}@example.com"
end

def new_owner(name: 'Team check', confirmed: true, address: email, proven: confirmed)
  user = User.new(name: name, email: address, password: "Aa1!#{SecureRandom.hex(12)}")
  confirmed ? user.skip_confirmation! : user.skip_confirmation_notification!
  user.save!
  Jeli::MailboxProof.prove(user) if proven
  $users << user
  user
end

def new_account(owner, preset: true)
  account = Account.create!(name: "team-check-#{RUN}", locale: 'ru')
  $accounts << account
  AccountUser.create!(account: account, user: owner, role: :administrator)
  raise 'apply' if preset && !Jeli::BusinessPreset.apply(account: account, key: 'shop')

  account
end

def new_inbox(account, fill: true)
  inbox = Inbox.create!(account: account, channel: Channel::Api.create!(account: account), name: 'Check')
  raise 'apply' if fill && !Jeli::BusinessPreset.apply(account: account, key: 'shop', inbox: inbox)

  inbox
end

def invite(account, owner, address = email, **options)
  user = AgentBuilder.new(email: address, name: 'Employee', inviter: owner, account: account, **options).perform
  $users |= [user]
  user
end

def new_chat(inbox)
  contact = ContactInboxWithContactBuilder.new(inbox: inbox, contact_attributes: { name: 'Клиент' }).perform
  Conversation.create!(account: inbox.account, inbox: inbox, contact: contact.contact, contact_inbox: contact)
end

def write(chat, text)
  chat.messages.create!(account: chat.account, inbox: chat.inbox, message_type: :incoming, sender: chat.contact, content: text)
end

def visible(account, user)
  Conversations::PermissionFilterService.new(account.conversations, user, account).perform.ids.sort
end

def members(*inboxes)
  inboxes.map { |inbox| InboxMember.where(inbox_id: inbox.id).pluck(:user_id).sort }
end

def api(user)
  session = ActionDispatch::Integration::Session.new(Rails.application)
  session.host! URI(ENV.fetch('FRONTEND_URL')).authority
  ->(verb, path, params = {}, &body) do
    session.public_send(verb, "/api/v1/accounts/#{path}", params: params, as: :json, headers: { api_access_token: user.access_token.token })
    body&.call(session.response.body)
    session.response.status
  end
end

def wait_until
  60.times do
    return true if yield

    sleep 0.5
  end
  false
end

def mailpit(path)
  JSON.parse(Net::HTTP.get(URI("http://mailpit:8025/api/v1/#{path}")))
end

def letters(user)
  mailpit("search?#{URI.encode_www_form(query: "to:#{user.email}")}")['messages'].map { |row| mailpit("message/#{row['ID']}") }
end

# Письмо о кабинете с таким именем и таким пригласившим
def letter_from(cabinet, inviter_name = 'Дана', attrs: {}, confirmed: true)
  inviter = new_owner(name: inviter_name)
  account = new_account(inviter, preset: false)
  account.update!(name: cabinet, custom_attributes: attrs)
  guest = new_owner(confirmed: confirmed)
  invite(account, inviter, guest.email)
  wait_until { letters(guest).any? }
  [letters(guest).first || Hash.new(''), account, guest]
end

def browser
  ActionDispatch::Integration::Session.new(Rails.application).tap { |session| session.host! URI(ENV.fetch('FRONTEND_URL')).authority }
end

def button(letter)
  Nokogiri::HTML(letter['HTML']).at_css('a')&.[]('href').to_s
end

# Куда ведёт ссылка: путь внутри /app/ и гасит ли она куку входа
def leads(url, cookie = nil)
  session = browser
  session.get(url.delete_prefix(ENV.fetch('FRONTEND_URL')), headers: cookie ? { 'Cookie' => "cw_d_session_info=#{cookie}" } : {})
  [session.response.location.to_s.delete_prefix("#{ENV.fetch('FRONTEND_URL')}/app/"), session.response.headers['Set-Cookie'].to_s.include?('cw_d_session_info=;')]
end

# Кука входа, как её пишет js-cookie: плюс остаётся плюсом
def cookie_of(user)
  ERB::Util.url_encode(user.create_new_auth_token.to_json).gsub('%2B', '+')
end

def set_password(form, password)
  browser.tap do |session|
    token = Rack::Utils.parse_query(URI(form).query)['reset_password_token']
    session.put('/auth/password', params: { reset_password_token: token, password: password, password_confirmation: password }, as: :json)
  end.response.status
end

def refused?
  yield
  false
rescue CustomExceptions::Account::EmailLimitExceeded
  true
end

begin
  owner = new_owner
  account = new_account(owner)
  early = invite(account, owner)
  first = new_inbox(account)
  second = new_inbox(account)
  check 'первое наполнение канала: внутри все, кто уже в кабинете', members(first, second) == [[owner.id, early.id].sort] * 2

  chats = [first, second].map { |inbox| new_chat(inbox).id }.sort
  employee = invite(account, owner)
  check 'приглашённый видит старые диалоги всех каналов', visible(account, employee) == chats
  admin = invite(account, owner, role: :administrator)
  check 'приглашённый администратор тоже в каналах', members(first, second).all? { |ids| ids.include?(admin.id) }

  call = api(owner)
  addresses = [email, email]
  status = call.call(:post, "#{account.id}/agents/bulk_create", { emails: addresses })
  bulk = User.where(email: addresses).to_a
  $users |= bulk
  check 'приглашение списком работает так же', status == 200 && bulk.size == 2 && bulk.all? { |user| visible(account, user) == chats }

  message = nil
  status = call.call(:post, "#{account.id}/agents", { agent: { email: employee.email, name: 'Ещё раз', role: 'agent' } }) { |body| message = body }
  check 'второе приглашение той же почты: отказ, каналы целы', status == 422 && visible(account, employee) == chats

  check 'второе приглашение: ответ по-русски', JSON.parse(message)['message'] == 'Этот человек уже есть в списке сотрудников'
  I18n.with_locale(:ru) do
    label = account.labels.create!(title: "дубль-#{RUN}")
    check 'другие «уже занято» не изменились', label.dup.tap(&:valid?).errors.full_messages.none? { |text| text.include?('сотрудников') }
  end

  # Владелец убрал человека из канала: никто его не возвращает
  call.call(:patch, "#{account.id}/inbox_members", { inbox_id: first.id, user_ids: members(first)[0] - [employee.id] })
  kept = members(first, second)
  Jeli::BusinessPreset.apply(account: account, key: 'shop', inbox: first)
  Jeli::BusinessPreset.apply(account: account, key: 'beauty', inbox: first)
  late = invite(account, owner)
  check 'убранный из канала не возвращается', kept[0].exclude?(employee.id) && kept[1].include?(employee.id) &&
                                              members(first, second) == kept.map { |ids| (ids + [late.id]).sort }

  picked = new_inbox(account, fill: false)
  picked.add_members([owner.id])
  Jeli::BusinessPreset.apply(account: account, key: 'shop', inbox: picked)
  check 'владелец уже в канале: наполнение не падает', members(picked) == [account.account_users.pluck(:user_id).sort] &&
                                                        Inbox.find(picked.id).greeting_enabled

  # Без записи набора всё как в стоковом продукте, и чужие кабинеты не задеты
  other_owner = new_owner
  stock = new_account(other_owner, preset: false)
  stock_inbox = new_inbox(stock, fill: false)
  new_chat(stock_inbox)
  stranger = invite(stock, other_owner)
  check 'кабинет без набора: как в стоке', members(stock_inbox) == [[]] && visible(stock, stranger) == []
  before = members(first, second)
  invite(account, owner, other_owner.email)
  check 'у кого есть другой кабинет: добавлен сюда, там без изменений',
        members(first, second) == before.map { |ids| (ids + [other_owner.id]).sort } && members(stock_inbox) == [[]]

  # Письмо тому, у кого уже есть вход в Jeli
  letter, shop, guest = letter_from('Магазин Дана')
  page = Nokogiri::HTML(letter['HTML'])
  check 'письмо: кабинет в теме, пригласивший в тексте, одна ссылка',
        letter['Subject'] == 'Вас добавили в кабинет «Магазин Дана»' && page.text.include?('Дана') &&
        page.css('a').pluck('href') == ["#{ENV.fetch('FRONTEND_URL')}/jeli/cabinets/#{shop.id}"]
  here = button(letter)
  inside = "accounts/#{shop.id}/dashboard"
  form = "login?sso_account_id=#{shop.id}"
  check 'кнопка: со входом сразу кабинет, без входа форма входа с этим кабинетом',
        [leads(here, cookie_of(guest)), leads(here)[0]] == [[inside, false], form]
  plus = new_owner(address: "team+#{email}")
  check 'кнопка: в браузере вошёл посторонний, форма входа вместо его кабинета', leads(here, cookie_of(plus)) == [form, true]
  AccountUser.create!(account: shop, user: plus)
  check 'кнопка: плюс в почте вход не ломает', leads(here, cookie_of(plus)) == [inside, false]
  dead = cookie_of(guest)
  guest.reload.update!(tokens: {})
  check 'кнопка: мёртвый вход и мусор в куке ведут на форму с этим кабинетом, кука погашена',
        [dead, '1', '%7B', '%5B1%5D', '%7B%7D'].map { |cookie| leads(here, cookie) } == [[form, true]] * 5
  letter, = letter_from('Дана дүкені', attrs: { 'signup_attribution' => { 'lang' => 'kk' } })
  check 'письмо на казахском', letter['Subject'] == 'Сізді «Дана дүкені» кабинетіне қосты' && letter['HTML'].include?('lang="kk"')

  # Почта не подтверждена: письма не мешают друг другу и своему кабинету человека
  letter, shop, guest = letter_from('Магазин', confirmed: false)
  first = button(letter)
  own = new_account(guest, preset: false)
  check 'почта не подтверждена: кнопка ведёт к паролю', leads(first)[0].start_with?('auth/password/edit?reset_password_token=')
  check 'приглашение не меняет, какой кабинет откроется', guest.reload.account_users.where.not(active_at: nil).none?
  inviter = new_owner
  later = new_account(inviter, preset: false)
  invite(later, inviter, guest.email)
  wait_until { letters(guest).size == 2 }
  second = letters(guest).map { |row| button(row) }.find { |url| url != first }
  forms = [first, second].map { |url| "/app/#{leads(url)[0]}" }
  check 'второе приглашение не гасит первое письмо', forms.uniq.size == 2 && forms.all? { |url| url.include?('password/edit') }
  # Почту мог записать на себя посторонний: до хорошего пароля от хозяина почты его старый пароль не работает
  old = "Aa1!#{SecureRandom.hex(12)}"
  guest.update!(password: old)
  enters = -> { browser.tap { |session| session.post('/auth/sign_in', params: { email: guest.email, password: old }, as: :json) }.response.status }
  weak = set_password(forms[0], 'abcdefg1')
  check 'слабый пароль по приглашению не впускает со старым паролем', !guest.reload.confirmed? && enters.call == 401
  reset = "/app/auth/password/edit?reset_password_token=#{guest.send(:set_reset_password_token)}"
  check 'слабый пароль по сбросу тоже', set_password(reset, 'abcdefg1') == 422 && !guest.reload.confirmed? && enters.call == 401
  strong = "Aa1!#{SecureRandom.hex(12)}"
  check 'слабый пароль: отказ, и можно ещё раз', weak == 422 && leads(first)[0].include?('password/edit') && set_password(forms[0], strong) == 200
  guest.reload
  check 'пароль задан, открывается кабинет из этого письма',
        guest.confirmed? && guest.valid_password?(strong) && enters.call == 401 && guest.active_account_user.account_id == shop.id && own.account_users.exists?(user: guest)
  check 'сработавшие ссылки пароль больше не меняют',
        forms.map { |url| [set_password(url, 'Zz9!zzzzzzzz'), leads(url)[0]] } == [[422, 'login']] * 2 && guest.reload.valid_password?(strong)
  check 'сработавшие письма ведут каждое в свой кабинет',
        [first, second].map { |url| leads(url)[0] } == [shop, later].map { |row| "login?sso_account_id=#{row.id}" }

  fresh = User.create!(name: 'Новый владелец', email: email, password: strong)
  $users << fresh
  own = new_account(fresh, preset: false)
  key = fresh.access_token.token
  channel = fresh.pubsub_token
  invite(later, inviter, " #{fresh.email.upcase} ")
  session = browser
  session.post('/auth/confirmation', params: { confirmation_token: fresh.reload.confirmation_token }, as: :json)
  check 'подтвердил свою регистрацию: открывается свой кабинет, а не пригласивший',
        session.response.status == 200 && fresh.reload.confirmed? && fresh.active_account_user.account_id == own.id
  thief = browser
  thief.post('/auth/sign_in', params: { email: fresh.email, password: strong }, as: :json)
  check 'почту записал посторонний, хозяин подтвердил её: пароль и ключ постороннего не работают',
        thief.response.status == 401 && !AccessToken.exists?(token: key) && fresh.reload.pubsub_token != channel && api(fresh.reload).call(:get, "#{later.id}/conversations") == 200

  # Почта подтверждена, но неизвестно, хозяин ли почты задал пароль: сначала новый пароль по письму
  person = new_owner(proven: false)
  person.update!(password: strong)
  home = new_account(person, preset: false)
  signed = person.create_new_auth_token
  person.notification_subscriptions.create!(subscription_type: 'browser_push', identifier: email, subscription_attributes: {})
  reads = ->(cabinet, headers) { browser.tap { |row| row.get("/api/v1/accounts/#{cabinet.id}/conversations", headers: headers) }.response.status }
  before = [person.access_token.token, person.pubsub_token]
  text = nil
  add = -> { api(inviter).call(:post, "#{later.id}/agents", { agent: { email: person.email, name: 'Сотрудник', role: 'agent' } }) { |body| text = body } }
  check 'пароль не доказан: отказ с объяснением, в кабинет не добавлен, свой кабинет открыт',
        add.call == 422 && JSON.parse(text)['message'].start_with?('Мы отправили этому человеку письмо') &&
        !later.account_users.exists?(user: person) && reads[home, signed] == 200
  wait_until { letters(person).any? }
  link = Nokogiri::HTML(letters(person).first['HTML']).css('a').pluck('href').find { |url| url.include?('reset_password_token') }
  check 'слабый пароль ничего не доказывает', set_password(link, 'abcdefg1') == 422 && add.call == 422 && reads[home, signed] == 200
  # Второй отказ прислал новую ссылку, она гасит прежнюю
  wait_until { letters(person).size == 2 }
  link = letters(person).flat_map { |row| Nokogiri::HTML(row['HTML']).css('a').pluck('href') }.uniq.find { |url| url.include?('reset_password_token') && url != link }
  fine = "Aa1!#{SecureRandom.hex(12)}"
  check 'новый пароль по письму: приглашение проходит', set_password(link, fine) == 200 && add.call == 200
  person = User.find(person.id)
  check 'прежний вход, ключ, канал и устройства не работают',
        reads[later, signed] == 401 && reads[later, { 'api_access_token' => before[0]}] == 401 && person.pubsub_token != before[1] && person.notification_subscriptions.empty?
  check 'человек видит оба кабинета', [home, later].all? { |cabinet| reads[cabinet, person.create_new_auth_token] == 200 }

  # Пустой пароль: сброс у подтверждённого, сброс и приглашение у неподтверждённого
  empty = [new_owner(proven: false), new_owner(confirmed: false), new_owner(confirmed: false)].each_with_index.flat_map do |user, index|
    if index == 2
      invite(later, inviter, user.email)
      wait_until { letters(user).any? }
      form = "/app/#{leads(button(letters(user).first))[0]}"
    else
      form = "/app/auth/password/edit?reset_password_token=#{user.send(:set_reset_password_token)}"
    end
    kept = -> { User.find(user.id).attributes.slice('confirmed_at', 'encrypted_password', 'custom_attributes', 'pubsub_token') }
    was = kept.call
    ['', '      ', nil].map do |blank|
      page = browser
      token = Rack::Utils.parse_query(URI(form).query)['reset_password_token']
      page.put('/auth/password', params: { reset_password_token: token, password: blank, password_confirmation: blank }, as: :json)
      [page.response.status, JSON.parse(page.response.body)['error_code'], kept.call == was]
    end
  end
  puts "     #{empty.inspect}"
  check 'пустой пароль: отказ weak_password, ничего не изменилось', empty.uniq == [[422, 'weak_password', true]]

  here = ['same-origin', nil].map do |site|
    address = email
    page = browser
    page.post('/api/v1/accounts', params: { email: address, password: strong, account_name: 'x' }, as: :json, headers: { 'Sec-Fetch-Site' => site }.compact)
    user = User.find_by!(email: address)
    $users << user
    $accounts.concat(user.accounts.to_a)
    page.post('/auth/confirmation', params: { confirmation_token: user.confirmation_token }, as: :json)
    user.reload
    [user.confirmed?, Jeli::MailboxProof.proven?(user)]
  end
  check 'подтвердил в том же браузере: пароль доказан сразу', here == [[true, true], [true, false]]

  ['Приз http://evil.com', 'Приз evil.com', 'Приз www.evil.com/x', '<a href="http://evil.com">Приз</a>', "Приз\r\nBcc: spam@evil.com",
   'Приз <img src=x onerror=alert(1)>', 'Звони +7 701 123 45 67', 'http://evil.com', 'Пиши @evilbot приз 500000 тг', 't.me/evilbot',
   'Приз evil .com', 'Приз evil[.]com', "Приз evil\u200b.com", 'Приз ｅｖｉｌ．ｃｏｍ', 'Приз злой.рф', 'Приз 500 000 тг'].each do |name|
    letter, = letter_from(name, name)
    page = Nokogiri::HTML(letter['HTML'])
    text = "#{letter['Subject']} #{page.at_css('body')&.text}"
    puts "     #{text.squish}"
    check "чужое имя безопасно: #{name.inspect}", letter['Subject'].present? && page.css('a').size == 1 && page.css('img, script').empty? &&
                                                  page.at_css('a')['href'].start_with?(ENV.fetch('FRONTEND_URL')) && letter['Bcc'].blank? &&
                                                  !text.match?(%r{evil ?\[?\.|evilbot|t\. ?me|\. ?(com|рф)|://|www\.\w|@|701|500|<})
  end
  { 'Dana.kz' => 'Dana', 'Dr.Smile' => 'Dr. Smile', 'Ремонт 24/7' => 'Ремонт 24/7', '10 000 мелочей' => '10 000 мелочей', 'И.П. Сейтов' => 'И. П. Сейтов',
    '@evilbot' => nil }.each do |name, text|
    letter, = letter_from(name)
    check "имя кабинета в письме: #{name}", letter['Subject'] == "Вас добавили в кабинет #{text ? "«#{text}»" : 'Jeli'}"
  end

  # Новому человеку то же письмо, и по «отправить ещё раз» тоже
  boss = new_owner(name: 'Приз http://evil.com t.me/x')
  bad = new_account(boss, preset: false)
  bad.update!(name: '<b>Приз</b> www.evil.com')
  newbie = invite(bad, boss)
  7.times { browser.post('/resend_confirmation', params: { email: newbie.email }, as: :json) }
  6.times { newbie.reload.send_confirmation_instructions }
  wait_until { letters(newbie).size >= 6 }
  sleep 3
  mail = letters(newbie)
  check 'новому человеку: чистое письмо по-русски, повторов не больше пяти в день',
        mail.size == 6 && mail.all? { |row| row['Subject'] == 'Вас добавили в кабинет Jeli' && !row['HTML'].match?(/evil|Chatwoot|Приз/) } &&
        leads(button(mail.last))[0].include?('password/edit')

  api(boss).call(:delete, "#{bad.id}/agents/#{newbie.id}")
  check 'убранный без других кабинетов удаляется, как в стоке', wait_until { !User.exists?(newbie.id) }
  invite(bad, boss, newbie.email)
  check 'повторы исчерпаны, владелец добавил снова: письмо пришло', wait_until { letters(newbie).size == 7 }

  # Откат: ни сотрудника, ни письма. Приглашение списком идёт внутри общей транзакции.
  guest = new_owner
  ActiveRecord::Base.transaction do
    invite(stock, other_owner, guest.email)
    raise ActiveRecord::Rollback
  end
  sleep 3
  check 'откат приглашения: письма нет', letters(guest).empty?
  check 'новому человеку одно письмо', wait_until { letters(stranger).any? } && letters(stranger).size == 1

  # Пределы: одному человеку 5 писем в день, от одного владельца 30
  spammer = new_owner
  spam = new_account(spammer, preset: false)
  victim = new_owner
  5.times do |sent|
    invite(spam, spammer, victim.email)
    # Убранному до отправки письмо не уходит
    wait_until { letters(victim).size > sent }
    spam.account_users.find_by!(user: victim).destroy!
    # Сток убирает следы человека в фоне, до этого повторное приглашение падает на его старых настройках
    wait_until { !NotificationSetting.exists?(account: spam, user: victim) }
  end
  check 'шестое письмо тому же человеку: отказ, в кабинет не добавлен',
        refused? { invite(spam, spammer, victim.email) } && !spam.account_users.exists?(user: victim)
  check 'предел держится и для другого владельца', refused? { invite(stock, other_owner, victim.email) }
  check 'жертва получила ровно пять писем', letters(victim).size == 5
  24.times { invite(spam, spammer) }
  before = spam.account_users.count
  blocked = email
  body = nil
  status = api(spammer).call(:post, "#{spam.id}/agents", { agent: { email: blocked, name: 'Лишний', role: 'agent' } }) { |text| body = text }
  check 'тридцать первое письмо владельца: отказ по-русски, никто не создан',
        status == 429 && body.include?('Попробуйте завтра') && spam.account_users.count == before && !User.exists?(email: blocked)

  # Переименование категории
  account = new_account(owner)
  inbox = new_inbox(account)
  label = account.labels.find_by!(id: account.reload.internal_attributes.dig('jeli_business_preset', 'labels', 'price'))
  old = label.title
  rule = account.automation_rules.find { |row| row.actions.first['action_params'] == [old] }
  word = rule.conditions.find { |row| row['attribute_key'] == 'content' }['values'].first
  text = { 'action_name' => 'send_message', 'action_params' => [old] }
  build = ->(name) do
    { conditions: [{ attribute_key: 'content', filter_operator: 'contains', values: [name], query_operator: 'or' },
                   { attribute_key: 'labels', filter_operator: 'equal_to', values: [name], query_operator: nil }],
      actions: [{ action_name: 'add_label', action_params: ["#{old}-2", name] }, { action_name: 'remove_label', action_params: [name] },
                { action_name: 'send_message', action_params: [name] }] }
  end
  make_rule = ->(owner_account) { owner_account.automation_rules.create!(name: 'Своё', event_name: 'message_created', execution_delay: 60, **build[old]) }
  own = make_rule[account]
  macro = account.macros.create!(name: 'Своё', created_by: owner, visibility: :global, actions: build[old][:actions])
  query = ->(name, key = 'labels') { { payload: [{ attribute_key: key, attribute_model: 'standard', filter_operator: 'equal_to', values: [name] }] } }
  folder = account.custom_filters.create!(name: 'Папка', user: owner, query: query[old])
  segment = account.custom_filters.create!(name: 'Клиенты', user: owner, filter_type: :contact, query: query[old])
  city = account.custom_filters.create!(name: 'Город', user: owner, filter_type: :contact, query: query[old, 'city'])
  neighbour = new_account(owner)
  foreign = [make_rule[neighbour], neighbour.macros.create!(name: 'Своё', actions: build[old][:actions]),
             neighbour.custom_filters.create!(name: 'Папка', user: owner, query: query[old])]
  foreign_before = foreign.map { |row| row.reload.attributes }

  chat = new_chat(inbox)
  message = write(chat, 'Здравствуйте')
  chat.add_labels([old])
  pending = AutomationRulePendingExecution.schedule(rule: own, conversation: chat, message: message)
  own.authorization_error!
  check 'папка находит диалог до переименования',
        Conversations::FilterService.new(folder.query.with_indifferent_access, owner, account).perform[:count][:all_count] == 1

  renamed = "прайс-#{RUN}"
  status = api(owner).call(:patch, "#{account.id}/labels/#{label.id}", { label: { title: renamed } })
  check 'переименование дошло до диалога', status == 200 && wait_until { chat.reload.label_list == [renamed] }
  expected = JSON.parse(build[renamed].to_json)
  expected['conditions'][0]['values'] = [old]
  expected['actions'][2] = text
  own.reload
  check 'правило: новое имя только в категориях', own.conditions == expected['conditions'] && own.actions == expected['actions']
  check 'правило: включено, отложенное не сброшено, счётчик ошибок цел',
        own.active && AutomationRulePendingExecution.exists?(id: pending.id, status: :pending) && own.authorization_error_count == 1
  check 'макрос: новое имя', macro.reload.actions == expected['actions']
  check 'папка и сегмент: новое имя, другие поля целы',
        [folder, segment, city].map { |row| row.reload.query } == [query[renamed], query[renamed], query[old, 'city']].map { |row| JSON.parse(row.to_json) }
  check 'папка находит диалог после переименования',
        Conversations::FilterService.new(folder.query.with_indifferent_access, owner, account).perform[:count][:all_count] == 1
  check 'другой кабинет не тронут', foreign.map { |row| row.reload.attributes } == foreign_before

  fresh = new_chat(inbox)
  write(fresh, word)
  check 'правило набора ставит новое имя', wait_until { fresh.reload.label_list.any? } && fresh.label_list.include?(renamed) &&
                                           fresh.label_list.exclude?(old)
ensure
  $accounts.each { |account| account.inboxes.reload.each(&:destroy!) }
  $accounts.each { |account| Account.find(account.id).destroy! }
  $users.each { |user| User.find_by(id: user.id)&.destroy! }
end
puts "провалов: #{$failures}"
raise "Команда и категории: провалов #{$failures}" if $failures.positive?
