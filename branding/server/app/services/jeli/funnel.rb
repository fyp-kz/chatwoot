# Воронка новых кабинетов: берём созданные в период, шаги считаем до сегодня. Всё из базы, отдельной таблицы нет.
# Шаг засчитан только по своему событию. Кнопка «Старт» в Telegram присылает /start: это ещё не сообщение клиента.
# Имён, телефонов и текста в ответе нет.
#   Jeli::Funnel.report(from: 7.days.ago, to: Time.current)
module Jeli::Funnel
  STEPS = {
    signup_done: 'accounts.created_at',
    email_confirmed: <<~SQL.squish,
      SELECT users.confirmed_at FROM account_users JOIN users ON users.id = account_users.user_id
      WHERE account_users.account_id = accounts.id AND account_users.role = 1 ORDER BY account_users.id LIMIT 1
    SQL
    channel_connected: 'SELECT MIN(inboxes.created_at) FROM inboxes WHERE inboxes.account_id = accounts.id',
    first_message_in: <<~SQL.squish,
      SELECT messages.created_at FROM messages
      WHERE messages.account_id = accounts.id AND messages.message_type = 0
        AND messages.content IS DISTINCT FROM '/start' ORDER BY messages.created_at LIMIT 1
    SQL
    first_reply_out: <<~SQL.squish
      SELECT messages.created_at FROM messages
      WHERE messages.account_id = accounts.id AND messages.message_type = 1 AND NOT messages.private
        AND messages.sender_type = 'User' ORDER BY messages.created_at LIMIT 1
    SQL
  }.freeze
  LABELS = %w[utm_source utm_medium utm_campaign utm_content utm_term lang].freeze

  def self.report(from:, to:)
    columns = STEPS.map { |name, sql| "(#{sql}) AS #{name}" }
    rows = Account.where(created_at: from..to).where("custom_attributes -> 'signup_attribution' IS NOT NULL").order(:id)
                  .select(:id, :custom_attributes, *columns).map do |account|
      { id: account.id, labels: account.custom_attributes['signup_attribution'].to_h.slice(*LABELS),
        **STEPS.keys.index_with { |step| account[step] } }
    end
    by_source = rows.group_by { |row| row[:labels].values_at(*LABELS.first(3)) }.map do |values, group|
      { **LABELS.first(3).map(&:to_sym).zip(values).to_h, **totals(group) }
    end
    { from: from, to: to, totals: totals(rows), by_source: by_source, accounts: rows }
  end

  def self.totals(rows)
    STEPS.keys.index_with { |step| rows.count { |row| row[step] } }
  end
  private_class_method :totals
end
