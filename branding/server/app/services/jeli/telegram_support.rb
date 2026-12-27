# Общее для приёма и отправки в Telegram.
module Jeli::TelegramSupport
  # HTTParty с пределом ожидания. Без повтора внутри Net::HTTP: он удваивает предел.
  class Http
    include HTTParty
    open_timeout 5
    read_timeout 10
    default_options[:max_retries] = 0

    # Ранний обрыв отправки даёт дубль, поэтому ждём дольше; фото для альбома Telegram скачивает сам до ответа.
    def self.post(url, options = {}, &)
      super(url, { read_timeout: url.end_with?('/sendMediaGroup') ? 60 : 30 }.merge(options), &)
    end
  end

  # Сессионный замок Postgres: открытой транзакции нет, поэтому сеть под ним ничего не держит в базе.
  def self.lock(name)
    connection = ActiveRecord::Base.connection
    key = "hashtextextended(#{connection.quote("jeli:telegram:#{name}")}, 0)"
    connection.execute("SELECT pg_advisory_lock(#{key})") # не дождались: освобождать нечего
    # Rails молча переподключается, и замок пропал бы вместе со старым соединением.
    # После raw_connection обрыв становится ошибкой, и задача повторится.
    session = connection.raw_connection
    begin
      yield
    ensure
      begin
        session.exec("SELECT pg_advisory_unlock(#{key})")
      rescue StandardError
        connection.throw_away! # замок умирает вместе с соединением
      end
    end
  end

  # Служебные пометки пишем в additional_attributes: external_source_ids Slack сравнивает целиком.
  def self.mark(message, attrs)
    Message.unscoped.where(id: message.id)
           .update_all(["additional_attributes = COALESCE(additional_attributes, '{}'::jsonb) || ?::jsonb", attrs.to_json])
  end

  # Сообщение из payload Telegram во всех диалогах этого чата. После переподключения номера повторяются,
  # поэтому сначала сверяем время, потом подключение. У старых и отправленных нами пометок нет.
  def self.original(inbox, data)
    chats = inbox.contact_inboxes.where(source_id: data.dig(:chat, :id).to_s)
    rows = Message.unscoped.where(inbox_id: inbox.id, source_id: data[:message_id].to_s)
                  .where(conversation_id: Conversation.where(contact_inbox_id: chats.select(:id)).select(:id))
                  .order(id: :desc).to_a
    rows.find { |row| row.additional_attributes.to_h['telegram_date'] == data[:date].to_i } ||
      rows.find { |row| [nil, data[:business_connection_id].to_s].include?(row.additional_attributes.to_h['telegram_connection']) }
  end
end
