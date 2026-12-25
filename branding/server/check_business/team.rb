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

def new_owner(name: 'Team check', confirmed: true)
  user = User.new(name: name, email: email, password: "Aa1!#{SecureRandom.hex(12)}")
  confirmed ? user.skip_confirmation! : user.skip_confirmation_notification!
  user.save!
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
  target = ->(cookie) do
    session = ActionDispatch::Integration::Session.new(Rails.application)
    session.host! URI(ENV.fetch('FRONTEND_URL')).authority
    session.get("/jeli/cabinets/#{shop.id}", headers: cookie ? { 'Cookie' => 'cw_d_session_info=1' } : {})
    [session.response.status, session.response.location]
  end
  check 'кнопка: со входом сразу кабинет, без входа форма входа с этим кабинетом',
        [target[true], target[false]] == ["accounts/#{shop.id}/dashboard", "login?sso_account_id=#{shop.id}"]
          .map { |path| [302, "#{ENV.fetch('FRONTEND_URL')}/app/#{path}"] }
  letter, = letter_from('Дана дүкені', attrs: { 'signup_attribution' => { 'lang' => 'kk' } })
  check 'письмо на казахском', letter['Subject'] == 'Сізді «Дана дүкені» кабинетіне қосты' && letter['HTML'].include?('lang="kk"')
  letter, = letter_from('Магазин', confirmed: false)
  href = Nokogiri::HTML(letter['HTML']).css('a').pluck('href')
  check 'почта не подтверждена: одна ссылка, задать пароль', href.size == 1 && href[0].include?('/app/auth/password/edit?reset_password_token=')

  ['Приз http://evil.com', 'Приз evil.com', 'Приз www.evil.com/x', '<a href="http://evil.com">Приз</a>', "Приз\r\nBcc: spam@evil.com",
   'Приз <img src=x onerror=alert(1)>', 'Звони +7 701 123 45 67', 'http://evil.com'].each do |name|
    letter, = letter_from(name, name)
    page = Nokogiri::HTML(letter['HTML'])
    text = "#{letter['Subject']} #{page.at_css('body')&.text}"
    puts "     #{text.squish}"
    check "чужое имя безопасно: #{name.inspect}", letter['Subject'].present? && page.css('a').size == 1 && page.css('img, script').empty? &&
                                                  page.at_css('a')['href'].start_with?(ENV.fetch('FRONTEND_URL')) && letter['Bcc'].blank? &&
                                                  !text.match?(%r{evil\.com|://|www\.\w|@|701})
  end

  # Откат: ни сотрудника, ни письма. Приглашение списком идёт внутри общей транзакции.
  guest = new_owner
  ActiveRecord::Base.transaction do
    invite(stock, other_owner, guest.email)
    raise ActiveRecord::Rollback
  end
  sleep 3
  check 'откат приглашения: письма нет', letters(guest).empty?
  check 'новому человеку одно письмо, стоковое', wait_until { letters(stranger).any? } && letters(stranger).size == 1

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
