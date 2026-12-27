# Живые сообщения из messages.yml против правил Jeli::BusinessPreset: настоящий фильтр автоматизации и база, меньше минуты.
# Всё в одной транзакции, в конце она откатывается. Запуск: ci.sh messages
Rails.logger.level = :fatal

WORDS = YAML.safe_load_file(Jeli::BusinessPreset::FILE, aliases: true)
MESSAGES = YAML.safe_load_file(File.join(__dir__, 'messages.yml'))
$failures = 0
$totals = Hash.new(0)

def failure(text)
  $failures += 1
  puts "FAIL #{text}"
end

# Правила в базе и ключ категории, которую ставит каждое
def rules_of(account, key)
  titles = WORDS[key]['ru']['labels'].to_h { |label, text| [text['title'], label] }
  account.automation_rules.map { |rule| [rule, titles.fetch(rule.actions.dig(0, 'action_params', 0))] }
end

def labels_for(rules, conversation, text)
  message = conversation.messages.create!(account: conversation.account, inbox: conversation.inbox, sender: conversation.contact,
                                          message_type: :incoming, content: text)
  rules.select { |rule, _| AutomationRules::ConditionsFilterService.new(rule, conversation, { message: message }).perform }.map(&:last).sort
end

def judge(entry, got)
  want = entry['labels'].sort
  line = "#{entry['business']} «#{entry['text']}»: ждали #{want}, правила дали #{got}"
  $totals[got == want ? 'верно' : 'неверно'] += 1
  $totals['лишних категорий'] += (got - want).size
  $totals['пропущенных категорий'] += (want - got).size
  if entry['known']
    failure "known без why: #{line}" if entry['why'].blank?
    failure "known уже проходит, уберите пометку: #{line}" if got == want
  elsif got != want
    failure line
  end
end

ActiveRecord::Base.transaction do
  MESSAGES.group_by { |entry| entry['business'] }.each do |key, entries|
    account = Account.create!(name: 'messages-check', locale: 'ru')
    raise "Набор #{key} не создан" unless WORDS.key?(key) && Jeli::BusinessPreset.apply(account: account, key: key)

    rules = rules_of(account, key)
    raise "#{key}: в базе не все правила" unless rules.map(&:last).sort == WORDS[key]['rules'].pluck('label').sort

    inbox = Inbox.create!(account: account, name: 'Check', channel: Channel::WebWidget.create!(account: account, website_url: 'https://example.invalid'))
    contact = Contact.create!(account: account, name: 'Check')
    link = ContactInbox.create!(contact: contact, inbox: inbox, source_id: SecureRandom.uuid)
    # Свой диалог на каждое сообщение: сток ограничивает их число в минуту.
    entries.each do |entry|
      conversation = Conversation.create!(account: account, inbox: inbox, contact: contact, contact_inbox: link)
      judge(entry, labels_for(rules, conversation, entry['text']))
    end
    puts "ok   #{key}: сообщений #{entries.size}"
  end
  raise ActiveRecord::Rollback
end

# У обучения свой список исключений цены («баға» это и оценка): общие слова в нём должны быть все.
common, school = %w[shop school].map { |key| WORDS[key]['rules'].find { |rule| rule['label'] == 'price' }['none'] }
failure "школе не хватает общих исключений цены: #{common - school}" if (common - school).any?

puts "всего #{MESSAGES.size}, known #{MESSAGES.count { |entry| entry['known'] }}, #{$totals.map { |name, count| "#{name} #{count}" }.join(', ')}"
puts "провалов: #{$failures}"
raise "messages.yml: провалов #{$failures}" if $failures.positive?
