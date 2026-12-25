# Подключение бота. Токен вынимаем из любого вставленного текста, ждём Telegram не дольше 10 секунд
# и не сохраняем канал, в который сообщения не придут. Подмешан в Channel::Telegram.
module Jeli::ChannelTelegram
  SECONDS = 4.5 # на каждый из двух запросов
  TOKEN = /\A\w+:[\w-]+\z/

  # Люди копируют всё сообщение BotFather, в нём есть и время вида 12:30.
  def bot_token=(value)
    super(value.to_s[/\d{6,}:[\w-]{30,}/] || value.to_s.strip)
  end

  private

  def ensure_valid_bot_token
    bot = telegram_request('getMe')
    self.bot_name = bot['username'] if bot
  end

  # Без deleteWebhook: setWebhook заменяет адрес сам. Пустой allowed_updates возвращает набор по умолчанию
  # (в нём и личные business-сообщения), иначе остался бы выбор прежнего сервиса, где стоял бот.
  def setup_telegram_webhook
    url = "#{ENV.fetch('FRONTEND_URL', nil)}/webhooks/telegram/#{bot_token}"
    return if telegram_request('setWebhook', url: url, allowed_updates: '[]') || !will_save_change_to_bot_token?

    raise ActiveRecord::RecordInvalid, self
  end

  # POST: запрос GET при обрыве Net::HTTP повторяет сам и удваивает ожидание.
  def telegram_request(method, body = {})
    return telegram_error(:token_format) unless bot_token.to_s.match?(TOKEN)

    response = Timeout.timeout(SECONDS) { HTTParty.post("#{telegram_api_url}/#{method}", body: body, timeout: SECONDS) }
    answer = response.parsed_response if response.success?
    return answer['result'] if answer.is_a?(Hash) && answer['result']
    return telegram_error(:token_rejected) if [401, 403, 404].include?(response.code)

    telegram_error(method == 'setWebhook' ? :webhook_failed : :telegram_unreachable)
  rescue Timeout::Error, SocketError, SystemCallError, IOError, OpenSSL::SSL::SSLError, HTTParty::Error, JSON::ParserError => e
    Rails.logger.warn("Telegram #{method}: #{e.class}") # текст ошибки может содержать токен
    telegram_error(:telegram_unreachable)
  end

  def telegram_error(code)
    errors.add(:bot_token, code, message: I18n.t("jeli_start.#{code}", locale: :ru))
    nil
  end
end
