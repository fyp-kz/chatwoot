# Письмо владельцу: кто написал вчера и кто ждёт сейчас. Считает людей, а не диалоги.
class Jeli::DailySummary
  KEY = 'jeli_daily_summary'.freeze
  # +05 как в Казахстане: Asia/Almaty на сервере ещё +06.
  ZONE = ActiveSupport::TimeZone['Asia/Tashkent']
  LIMIT = 10

  # Человеческий ответ после сообщения messages, как Message#human_response?, и ещё два случая:
  # ответ владельца со своего телефона в Telegram Business приходит без отправителя и без external_echo,
  # а не доставленное сообщение ответом не считается.
  # ponytail: файл от правила автоматизации в таком чате тоже без отправителя и сойдёт за ответ владельца;
  # понадобится точность, пометить эхо в Jeli::TelegramBusiness.
  ANSWERED = <<~SQL.squish.freeze
    EXISTS (
      SELECT 1 FROM messages r
      WHERE r.conversation_id = messages.conversation_id
        AND (r.created_at, r.id) > (messages.created_at, messages.id)
        AND r.message_type = 1 AND NOT r.private AND r.status IS DISTINCT FROM 3
        AND COALESCE((r.content_attributes #>> '{}')::json ->> 'automation_rule_id', '') = ''
        AND COALESCE(r.additional_attributes ->> 'campaign_id', '') = ''
        AND (r.sender_type = 'User'
          OR (r.content_attributes #>> '{}')::json ->> 'external_echo' = 'true'
          OR (r.sender_type IS NULL AND conversations.additional_attributes ->> 'business_connection_id' <> ''
            AND (r.content_attributes #>> '{}')::json ->> 'telegram_offline' IS NULL))
    )
  SQL
  # Владелец закрыл диалог без ответа: старые сообщения больше не ждут.
  CLOSED = <<~SQL.squish.freeze
    EXISTS (
      SELECT 1 FROM reporting_events e
      WHERE e.conversation_id = messages.conversation_id AND e.name = 'conversation_resolved'
        AND e.event_end_time > messages.created_at
    )
  SQL

  class << self
    # Отметки «отправлено» и «отписан» по номеру пользователя; чужие ключи столбца не трогаем.
    def change(account)
      account.with_lock do
        state = state(account)
        yield state
        account.update_columns(internal_attributes: account.internal_attributes.merge(KEY => state))
      end
    end

    def state(account)
      { 'sent' => {}, 'off' => [] }.merge(account.internal_attributes[KEY] || {})
    end

    def kazakh?(account)
      account.custom_attributes&.dig('signup_attribution', 'lang') == 'kk'
    end

    # Имя пишет незнакомец: без почты, телефона, переносов и всего, что почта превратит в ссылку.
    def clean(name)
      text = name.to_s.unicode_normalize(:nfkc).gsub(/\p{C}/, ' ')
                 .gsub(/\S+@\S+/, ' ').gsub(%r{\w+://\S*}, ' ')
                 .gsub(/\+?\p{Nd}(?:[[:space:][:punct:]]*\p{Nd}){6,}/, ' ')
                 .gsub(/[.。](?=\S)/, '. ').squish
      text.truncate(40, omission: '…') if text.match?(/[^[:punct:][:space:]]/)
    end
  end

  def initialize(account, day)
    @account = account
    @day = day
    @now = Time.current
  end

  def blank?
    wrote.zero? && waiting.empty?
  end

  def wrote
    @wrote ||= people(yesterday)
  end

  def answered
    @answered ||= people(yesterday.where(ANSWERED))
  end

  # Начали ждать за последние 7 дней: [[[клиент, диалог], с какого времени]], дольше всех ждущие первыми.
  def waiting
    @waiting ||= unanswered.select { |_, since| since >= @now - 7.days }.uniq { |(contact_id, _), _| contact_id }
  end

  # Сколько людей ждут дольше недели: в списке их нет, но и «никто не ждёт» при них писать нельзя.
  def stale
    @stale ||= (unanswered.map { |(contact_id, _), _| contact_id }.uniq - waiting.map { |(contact_id, _), _| contact_id }).size
  end

  # [[имя, сколько ждёт, ссылка]]
  def longest
    rows = waiting.first(LIMIT)
    names = @account.contacts.where(id: rows.map { |(contact_id, _), _| contact_id }).pluck(:id, :name).to_h
    rows.map do |(contact_id, display_id), since|
      [self.class.clean(names[contact_id]) || pick('Без имени', 'Аты жоқ'), duration(@now - since), link("conversations/#{display_id}")]
    end
  end

  def subject
    [wrote.positive? && wrote_text, waiting.any? ? waiting_text : answered_text].compact_blank.join(', ').upcase_first
  end

  def wrote_text
    pick("вчера #{plural(wrote, 'написал', 'написали')} #{wrote} #{plural(wrote, 'человек', 'человека', 'человек')}",
         "кеше #{wrote} адам жазды").upcase_first
  end

  # Ведёт в сам диалог: любой список кабинета открывается на вкладке «Мои», а новые диалоги ни на кого не назначены.
  def button
    (_, display_id), = waiting.first || unanswered.last
    return [pick('Начать отвечать', 'Жауап беруді бастау'), link("conversations/#{display_id}")] if display_id

    [pick('Открыть кабинет', 'Кабинетті ашу'), link('dashboard')]
  end

  def pick(russian, kazakh)
    self.class.kazakh?(@account) ? kazakh : russian
  end

  private

  def incoming
    Message.unscoped.incoming.where(account_id: @account.id).joins(:conversation)
  end

  # waiting_since не годится: ответ владельца с телефона его не снимает, а ответ бота снимает.
  def unanswered
    @unanswered ||= incoming.where(conversations: { status: :open }).where.not(ANSWERED).where.not(CLOSED)
                            .group('conversations.contact_id', 'conversations.display_id')
                            .having('MIN(messages.created_at) <= ?', @now - 1.hour)
                            .minimum(:created_at).sort_by(&:last)
  end

  def yesterday
    incoming.where(created_at: (@day - 1).in_time_zone(ZONE)...@day.in_time_zone(ZONE))
  end

  def people(messages)
    messages.distinct.count('conversations.contact_id')
  end

  def waiting_text
    count = waiting.size
    pick("#{plural(count, 'ждёт', 'ждут')} ответа #{count}", "#{count} адам жауап күтіп отыр")
  end

  def answered_text
    pick("ответ #{plural(answered, 'получил', 'получили')} #{answered}", "жауап алғаны: #{answered}")
  end

  def duration(seconds)
    days, hours = (seconds / 1.hour).floor.divmod(24)
    [[days, pick(plural(days, 'день', 'дня', 'дней'), 'күн')], [hours, pick(plural(hours, 'час', 'часа', 'часов'), 'сағат')]]
      .reject { |count, _| count.zero? }.map { |part| part.join(' ') }.join(' ')
  end

  def plural(count, one, few, many = few)
    return many if (11..14).cover?(count % 100)

    { 1 => one, 2 => few, 3 => few, 4 => few }.fetch(count % 10, many)
  end

  def link(path)
    "#{ENV.fetch('FRONTEND_URL')}/app/accounts/#{@account.id}/#{path}"
  end
end
