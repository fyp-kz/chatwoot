# Самопроверка Jeli::BusinessPreset на стенде, около минуты: bin/stand N rails "$(cat branding/server/check_business/preset.rb)"
# Создаёт свои кабинеты и бота, в конце удаляет их.
require 'net/http'
Rails.logger.level = :fatal

PRESET = Jeli::BusinessPreset
DATA_FILE = YAML.safe_load_file(PRESET::FILE, aliases: true)
RUN = SecureRandom.hex(4)
BOT = "#{SecureRandom.random_number(10**9) + 10**9}:check".freeze
$failures = 0
$accounts = []
$users = []

def check(name, passed)
  $failures += 1 unless passed
  puts "#{passed ? 'ok  ' : 'FAIL'} #{name}"
end

def new_user
  user = User.new(name: 'Preset check', email: "preset-#{RUN}-#{$users.size}@example.invalid", password: "Aa1!#{SecureRandom.hex(12)}")
  user.skip_confirmation!
  user.save!
  $users << user
  user
end

def new_account
  account = Account.create!(name: "preset-check-#{RUN}", locale: 'ru')
  $accounts << account
  AccountUser.create!(account: account, user: $users.first || new_user, role: :administrator)
  account
end

def new_inbox(account, channel = nil)
  channel ||= Channel::WebWidget.create!(account: account, website_url: 'https://example.invalid')
  Inbox.create!(account: account, channel: channel, name: 'Check')
end

def rows(account)
  [account.labels.reorder(:id), account.canned_responses.order(:id), account.automation_rules.order(:id), account.custom_filters.order(:id),
   account.inboxes.order(:id), WorkingHour.where(inbox_id: account.inboxes.ids).order(:id)].map do |list|
    list.reload.map { |row| row.attributes.except('updated_at') }
  end
end

def apply(account, key, **options)
  PRESET.apply(account: account, key: key, **options)
end

def in_threads(count)
  gate = Queue.new
  threads = Array.new(count) { Thread.new { gate.pop; ActiveRecord::Base.connection_pool.with_connection { yield } } }
  # В пуле пять соединений: своё отдаём потокам.
  ActiveRecord::Base.connection_handler.clear_active_connections!
  count.times { gate << true }
  threads.map(&:value)
end

def expected_hours(preset)
  preset['hours'].sort.map do |day, range|
    range == 'closed' ? [day, true, nil, nil, nil, nil] : [day, false, *range.scan(/\d+/).map(&:to_i)]
  end
end

def complete?(account, inbox, key, locale)
  preset = DATA_FILE[key]
  texts = preset[locale]
  labels = account.labels.reload.map { |l| [l.title, l.description, l.color, l.show_on_sidebar] }.sort
  inbox = Inbox.find(inbox.id)
  labels == preset['labels'].map { |k, color| [texts['labels'][k]['title'], texts['labels'][k]['description'], color, true] }.sort &&
    account.canned_responses.pluck(:short_code, :content).sort == texts['canned'].map { |c| c.values_at('code', 'text') }.sort &&
    account.automation_rules.pluck(:name).sort == preset['rules'].map { |r| texts['rules'][r['label']]['name'] }.sort &&
    account.custom_filters.pluck(:name) == [texts['folder']['name']] &&
    inbox.greeting_enabled && inbox.greeting_message == texts['greeting'] && inbox.out_of_office_message == texts['out_of_office'] &&
    inbox.working_hours_enabled && inbox.working_hours.order(:day_of_week)
                                        .pluck(:day_of_week, :closed_all_day, :open_hour, :open_minutes, :close_hour, :close_minutes) == expected_hours(preset)
end

def rules_valid?(account, key, locale)
  account.automation_rules.all? do |rule|
    source = DATA_FILE[key]['rules'].find { |r| DATA_FILE[key][locale]['rules'][r['label']]['name'] == rule.name }
    words = rule.conditions.select { |c| c['attribute_key'] == 'content' }.pluck('values')
    AutomationRules::ConditionValidationService.new(rule).perform && rule.active && rule.event_name == 'message_created' &&
      words == [source['any'], source['none']].compact_blank && words.flatten.none? { |w| w.match?(/[%_\\]|\A\s|\s\z/) } &&
      rule.conditions.map { |c| c['query_operator'] } == (['and'] * (rule.conditions.size - 1)) + [nil] &&
      rule.actions == [{ 'action_name' => 'add_label', 'action_params' => [DATA_FILE[key][locale]['labels'][source['label']]['title']] }]
  end
end

# Ошибка SQL посередине: без точки сохранения она отравила бы и транзакцию вызывающего.
module BreakPreset
  private

  def add_folder
    super
    ActiveRecord::Base.connection.execute('SELECT 1/0') if $break
  end
end
PRESET.prepend(BreakPreset)

def push(chat, text, business: false)
  body = { chat_id: chat, text: text, token: BOT }
  body.merge!(type: 'business_message', business_connection_id: "check-#{RUN}") if business
  Net::HTTP.post(URI('http://telegram:8200/push'), body.to_json, 'Content-Type' => 'application/json')
end

# Ждёт, пока очередь сохранит сообщение и правило поставит категорию, и отдаёт тексты автоответов.
def auto_replies(inbox, chat, text, label, business: false)
  push(chat, text, business: business)
  conversation = nil
  60.times do
    sleep 0.5
    conversation = inbox.conversations.where("additional_attributes ->> 'chat_id' = ?", chat.to_s).last
    break if conversation && conversation.reload.label_list.include?(label)
  end
  sleep 1.5
  return :no_label unless conversation&.label_list&.include?(label)

  conversation.messages.template.reorder(:id).pluck(:content)
end

begin
  DATA_FILE.each_key do |key|
    %w[ru kk].each do |locale|
      account = new_account
      first = apply(account, key, locale: locale)
      inbox = new_inbox(account)
      second = apply(account, key, inbox: inbox, locale: locale)
      check "#{key}/#{locale}: всё создано", first && second && complete?(account, inbox, key, locale)
      check "#{key}/#{locale}: правила верны", account.automation_rules.size.between?(2, 3) && rules_valid?(account, key, locale)
      folder = account.custom_filters.first
      found = Conversations::FilterService.new(folder.query.with_indifferent_access, $users.first, account).perform
      check "#{key}/#{locale}: папка открывается", found[:count][:all_count].zero?
      before = rows(account)
      check "#{key}/#{locale}: повтор ничего не меняет", apply(account, key, inbox: inbox, locale: locale) && rows(account) == before
    end
  end
  check 'пояс канала +05:00', Time.now.in_time_zone(PRESET::TIMEZONE).formatted_offset == '+05:00'

  account = new_account
  apply(account, 'pharmacy', locale: 'fr')
  check 'неизвестные ключ и язык: other/ru', account.labels.pluck(:title).sort == DATA_FILE['other']['ru']['labels'].values.pluck('title').sort

  account = new_account
  results = in_threads(5) { apply(Account.find(account.id), 'shop') }
  inbox = new_inbox(account)
  results += in_threads(5) { apply(Account.find(account.id), 'shop', inbox: Inbox.find(inbox.id)) }
  check 'по 5 одновременных вызовов: без дублей', results.all? && complete?(account, inbox, 'shop', 'ru')

  account = new_account
  inbox = new_inbox(account)
  results = in_threads(5) { apply(Account.find(account.id), 'shop', inbox: Inbox.find(inbox.id)) }
  check '5 одновременных вызовов сразу с каналом: без дублей', results.all? && complete?(account, inbox, 'shop', 'ru')

  # Правки владельца, потом повтор и другой вид бизнеса
  renamed = account.labels.find_by!(title: DATA_FILE['shop']['ru']['labels']['price']['title'])
  renamed.update!(title: 'прайс-владельца')
  deleted = account.canned_responses.first.destroy!.short_code
  account.automation_rules.first.update!(active: false)
  account.custom_filters.destroy_all
  Inbox.find(inbox.id).update!(greeting_message: 'Своё приветствие')
  WorkingHour.find_by!(inbox_id: inbox.id, day_of_week: 1).update!(open_hour: 7, open_minutes: 30)
  # Новое имя категории в правила вносит фоновая задача: на медленной машине снимок успевал раньше неё
  60.times { break if account.automation_rules.reload.any? { |rule| rule.actions.to_s.include?('прайс-владельца') }; sleep 0.5 }
  before = rows(account)
  apply(account, 'shop', inbox: inbox)
  check 'правки владельца целы после повтора', rows(account) == before
  apply(account, 'beauty', inbox: inbox)
  after = rows(account)
  check 'другой вид только добавляет', before.zip(after).all? { |old, new| (old - new).empty? } && after.last(2) == before.last(2)
  check 'удалённое не вернулось с другим видом', !account.canned_responses.exists?(short_code: deleted) &&
                                                 !account.labels.exists?(title: DATA_FILE['shop']['ru']['labels']['price']['title'])

  # Все виды подряд, после каждого владелец удаляет или переименовывает все категории
  %w[ru kk].each do |locale|
    account = new_account
    seen = []
    back = []
    results = DATA_FILE.keys.map do |key|
      result = apply(account, key, locale: locale)
      titles = account.labels.reload.pluck(:title).grep_v(/\Aсвоё-/)
      back |= titles & seen
      seen |= titles
      account.labels.each_with_index { |label, index| index.even? ? label.destroy! : label.update!(title: "своё-#{label.id}") }
      result
    end
    expected = DATA_FILE.values.flat_map { |preset| preset[locale]['labels'].values.pluck('title') }.uniq
    check "#{locale}: удалённые и переименованные категории не вернулись", results.all? && back.empty? && (seen - expected).empty? && seen.any?
  end

  # У владельца уже есть своё с теми же именами и свои настройки канала
  account = new_account
  texts = DATA_FILE['shop']['ru']
  own = [account.labels.create!(title: texts['labels']['price']['title'], color: '#000000'),
         account.canned_responses.create!(short_code: texts['canned'][0]['code'], content: 'Моё')]
  inbox = new_inbox(account)
  inbox.update!(greeting_message: 'Черновик', timezone: 'Asia/Almaty')
  before = own.map { |row| row.reload.attributes }
  settings = Inbox.find(inbox.id).attributes
  check 'своё с тем же именем не тронуто', apply(account, 'shop', inbox: inbox) && own.map { |row| row.reload.attributes } == before &&
                                           account.labels.count == texts['labels'].size
  check 'настроенный канал не тронут', Inbox.find(inbox.id).attributes.except('updated_at') == settings.except('updated_at')

  other = new_inbox(new_account)
  before = Inbox.find(other.id).attributes
  check 'чужой канал не тронут', apply(account, 'shop', inbox: other) && Inbox.find(other.id).attributes == before

  account = new_account
  account.account_users.destroy_all
  check 'без администратора нет только папки', apply(account, 'shop') && account.custom_filters.none? && account.labels.any?

  # Переданный объект: свои несохранённые изменения целы, запись не затирается
  account = new_account
  inbox = new_inbox(account)
  account.name = 'preset-check-renamed'
  check 'несохранённое у вызывающего цело', apply(account, 'shop', inbox: inbox) && account.changed == ['name']
  check 'переданный канал обновлён', inbox.greeting_message == texts['greeting'] && inbox.timezone == PRESET::TIMEZONE
  account.update!(internal_attributes: account.internal_attributes.merge('check' => 1))
  check 'account.save не стирает запись', Account.find(account.id).internal_attributes.keys.sort == ['check', PRESET::LEDGER]

  # Сбой посередине внутри транзакции вызывающего
  $break = true
  result = nil
  inbox = nil
  account = ActiveRecord::Base.transaction do
    fresh = new_account
    inbox = new_inbox(fresh)
    result = apply(fresh, 'shop', inbox: inbox)
    fresh.labels.create!(title: 'после-сбоя')
    fresh
  end
  $break = false
  check 'сбой: false, вызывающий цел, следов нет',
        result == false && account.labels.reload.pluck(:title) == ['после-сбоя'] && account.canned_responses.none? &&
        account.automation_rules.none? && account.custom_filters.none? && !Inbox.find(inbox.id).greeting_enabled &&
        account.internal_attributes.empty? && Account.find(account.id).internal_attributes.empty?
  check 'после сбоя повтор всё создаёт', apply(account, 'shop', inbox: inbox) && account.canned_responses.count == texts['canned'].size
  check 'кабинета нет: false без исключения', apply(nil, 'shop') == false

  # Живой поток: Telegram стенда -> очередь -> автоответы и правило
  account = new_account
  inbox = new_inbox(account, Channel::Telegram.create!(account: account, bot_token: BOT))
  apply(account, 'shop', inbox: inbox)
  label = texts['labels']['price']['title']
  word = DATA_FILE['shop']['rules'].find { |r| r['label'] == 'price' }['any'].first
  hours = WorkingHour.where(inbox_id: inbox.id)
  hours.find_each { |day| day.update!(closed_all_day: false, open_all_day: true) }
  check 'бот: приветствие и категория', auto_replies(inbox, 101, word, label) == [texts['greeting']]
  check 'личный Telegram: без приветствия', auto_replies(inbox, 102, word, label, business: true) == []
  hours.find_each { |day| day.update!(open_all_day: false, closed_all_day: true) }
  check 'бот: ответ в нерабочее время', auto_replies(inbox, 103, word, label) == [texts['out_of_office']]
  check 'личный Telegram: без ответа в нерабочее время', auto_replies(inbox, 104, word, label, business: true) == []
  Inbox.find(inbox.id).update!(greeting_message: "#{texts['greeting'].gsub("\n", "\\\n")}\n")
  hours.find_each { |day| day.update!(closed_all_day: false, open_all_day: true) }
  check 'личный Telegram: пересохранённый наш текст молчит', auto_replies(inbox, 105, word, label, business: true) == []
  Inbox.find(inbox.id).update!(greeting_message: 'Мой текст', out_of_office_message: 'Меня нет')
  check 'личный Telegram: своё приветствие уходит', auto_replies(inbox, 106, word, label, business: true) == ['Мой текст']
  hours.find_each { |day| day.update!(open_all_day: false, closed_all_day: true) }
  check 'личный Telegram: свой ответ в нерабочее время уходит', auto_replies(inbox, 107, word, label, business: true) == ['Меня нет']
ensure
  $break = false
  $accounts.each { |account| account.inboxes.reload.each(&:destroy!) if Account.exists?(account.id) }
  $accounts.each { |account| Account.find_by(id: account.id)&.destroy! }
  $users.each { |user| User.find(user.id).destroy! }
  Net::HTTP.get(URI("https://api.telegram.org/bot#{BOT}/deleteWebhook"))
end
puts "провалов: #{$failures}"
raise "Jeli::BusinessPreset: провалов #{$failures}" if $failures.positive?
