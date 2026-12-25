# Стартовое наполнение кабинета под вид бизнеса, тексты и слова правил в business_preset.yml.
# Что уже создано, помнит запись LEDGER: удалённое и переименованное владельцем не возвращается.
class Jeli::BusinessPreset
  LEDGER = 'jeli_business_preset'.freeze
  EMPTY = { 'keys' => [], 'labels' => {}, 'titles' => {}, 'canned' => [], 'rules' => [], 'folders' => [], 'inboxes' => {} }.freeze
  FILE = File.join(__dir__, 'business_preset.yml')
  # +05 как в Казахстане: Asia/Almaty на сервере ещё +06, а Asia/Aqtobe нет в списке кабинета.
  TIMEZONE = 'Asia/Tashkent'.freeze

  def self.apply(account:, key:, inbox: nil, locale: 'ru')
    new(account, key, inbox, locale).apply
    Jeli::BusinessPresetAlerts.adopt_safely(account.id)
    true
  rescue StandardError => e
    ChatwootExceptionTracker.new(e, account: account).capture_exception
    false
  end

  def initialize(account, key, inbox, locale)
    # Файл читается при вызове: ошибка в нём не должна ломать запуск сервера.
    presets = YAML.safe_load_file(FILE, aliases: true)
    @caller = account
    @inbox = inbox
    @key = presets.key?(key.to_s) ? key.to_s : 'other'
    @data = presets.fetch(@key)
    @texts = @data.fetch(locale.to_s == 'kk' ? 'kk' : 'ru')
  end

  def apply
    ActiveRecord::Base.transaction(requires_new: true) do
      # Своя копия: у переданного кабинета могут быть несохранённые изменения, lock! на нём упадёт.
      @account = Account.lock.find(@caller.id)
      @ledger = EMPTY.deep_dup.merge(@account.internal_attributes[LEDGER] || {})
      fill_account unless @ledger['keys'].include?(@key)
      fill_inbox if @inbox
      @account.update_columns(internal_attributes: @account.internal_attributes.merge(LEDGER => @ledger))
      sync_caller
    end
  end

  private

  def fill_account
    add_labels
    add_canned_responses
    add_rules
    add_folder
    @ledger['keys'] << @key
  end

  # true один раз для каждого имени
  def first_time?(kind, name)
    @ledger[kind].exclude?(name) && @ledger[kind].push(name).present?
  end

  def add_labels
    @data['labels'].each do |key, color|
      next if @ledger['labels'].key?(key)

      text = @texts['labels'].fetch(key)
      title = text['title'].downcase
      # Одно название бывает у разных ключей («запись»: booking и signup): помним и его.
      @ledger['labels'][key] = @ledger['titles'][title] ||=
        (@account.labels.find_by(title: title) ||
         @account.labels.create!(title: title, description: text['description'], color: color, show_on_sidebar: true)).id
    end
  end

  # nil, если владелец удалил категорию; новое имя, если переименовал
  def label_title(key)
    @account.labels.find_by(id: @ledger['labels'][key])&.title
  end

  def add_canned_responses
    @texts['canned'].each do |item|
      next if !first_time?('canned', item['code']) || @account.canned_responses.exists?(short_code: item['code'])

      @account.canned_responses.create!(short_code: item['code'], content: item['text'])
    end
  end

  def add_rules
    @data['rules'].each do |rule|
      text = @texts['rules'].fetch(rule['label'])
      next if !first_time?('rules', text['name']) || @account.automation_rules.exists?(name: text['name'])
      next unless (title = label_title(rule['label']))

      @account.automation_rules.create!(
        name: text['name'], description: text['description'], event_name: 'message_created', active: true,
        conditions: rule_conditions(rule), actions: [{ action_name: 'add_label', action_params: [title] }]
      )
    end
  end

  def rule_conditions(rule)
    chain([
      { attribute_key: 'message_type', filter_operator: 'equal_to', values: ['incoming'] },
      { attribute_key: 'content', filter_operator: 'contains', values: rule['any'] },
      ({ attribute_key: 'content', filter_operator: 'does_not_contain', values: rule['none'] } if rule['none'].present?)
    ].compact)
  end

  # Вид, в котором условия хранит сам кабинет: связка у всех, кроме последнего.
  def chain(conditions)
    conditions.each_with_index.map do |condition, index|
      condition.merge(custom_attribute_type: '', query_operator: ('and' if index < conditions.size - 1)).compact
    end
  end

  def add_folder
    folder = @texts['folder']
    return if !first_time?('folders', folder['name']) || (title = label_title(folder['label'])).nil?

    query = { payload: chain([
      { attribute_key: 'labels', attribute_model: 'standard', filter_operator: 'equal_to', values: [title] },
      { attribute_key: 'status', attribute_model: 'standard', filter_operator: 'equal_to', values: ['open'] }
    ]) }
    @account.administrators.each do |user|
      own = @account.custom_filters.conversation.where(user: user)
      # create без «!»: исчерпанный лимит папок не повод отменять остальное
      own.create(name: folder['name'], query: query) unless own.exists?(name: folder['name'])
    end
  end

  def fill_inbox
    inbox = @account.inboxes.lock.find_by(id: @inbox.id)
    return if inbox.nil? || @ledger['inboxes'].key?(inbox.id.to_s)

    texts = {}
    if !inbox.greeting_enabled && inbox.greeting_message.blank?
      inbox.greeting_enabled = true
      texts['greeting_message'] = @texts['greeting']
    end
    if stock_hours?(inbox)
      inbox.assign_attributes(working_hours_enabled: true, timezone: TIMEZONE)
      inbox.working_hours.each { |day| day.update!(hours(@data['hours'].fetch(day.day_of_week))) }
      texts['out_of_office_message'] = @texts['out_of_office']
    end
    inbox.update!(texts)
    # Стоковый канал пуст: приглашённые до его подключения не увидели бы диалоги.
    inbox.add_members(@account.user_ids - inbox.member_ids)
    @ledger['inboxes'][inbox.id.to_s] = texts
    @inbox.reload unless @inbox.changed?
  end

  def stock_hours?(inbox)
    return false if inbox.working_hours_enabled || inbox.out_of_office_message.present? || inbox.timezone != 'UTC'

    # У закрытого дня часы пустые, а незаданные флаги false: сравниваем только заданное.
    inbox.weekly_schedule.map(&:compact_blank) == OutOfOffisable::DEFAULT_WORKING_HOURS.map { |day| day.stringify_keys.compact_blank }
  end

  def hours(range)
    open_hour, open_minutes, close_hour, close_minutes = range.scan(/\d+/).map(&:to_i)
    { closed_all_day: range == 'closed', open_hour: open_hour, open_minutes: open_minutes,
      close_hour: close_hour, close_minutes: close_minutes }
  end

  # Иначе следующий account.save у вызывающего вернёт старое значение колонки и сотрёт запись.
  def sync_caller
    dirty = @caller.internal_attributes_changed?
    @caller.internal_attributes = @caller.internal_attributes.merge(LEDGER => @ledger)
    @caller.clear_attribute_changes(['internal_attributes']) unless dirty
  end
end
