module Jeli::TelegramChannel
  HTTParty = Jeli::TelegramSupport::Http # сток внутри класса найдёт этот клиент раньше общего

  WRONG = 'Telegram не узнал токен. Скопируйте его в @BotFather целиком и вставьте ещё раз.'.freeze
  UNAVAILABLE = 'Telegram сейчас не отвечает, бот не подключён. С токеном всё может быть в порядке: попробуйте через минуту.'.freeze
  REFUSED = 'Telegram отказался подключить бота к Jeli. Напишите в поддержку Jeli.'.freeze
  ERRORS = { 401 => WRONG, 403 => WRONG, 404 => WRONG, 400 => REFUSED }.freeze

  private

  def ensure_valid_bot_token
    self.bot_token = bot_token.to_s.strip
    return if bot_token.blank?

    result, error = setup_call(:get, 'getMe')
    error ? errors.add(:base, error) : self.bot_name = result['username']
  end

  def setup_telegram_webhook
    # Без deleteWebhook: setWebhook заменяет адрес сам, а сбой между ними отключал бы работающий канал.
    _result, error = setup_call(:post, 'setWebhook', body: { url: "#{ENV.fetch('FRONTEND_URL', nil)}/webhooks/telegram/#{bot_token}" })
    return unless error
    return Rails.logger.warn("Telegram: адрес канала #{id} не обновлён") unless will_save_change_to_bot_token?

    errors.add(:base, error)
    raise ActiveRecord::RecordInvalid, self
  end

  # Два запроса должны уложиться в 15 секунд, отпущенные на весь запрос кабинета.
  def setup_call(verb, method, **options)
    response = HTTParty.public_send(verb, "#{telegram_api_url}/#{method}", **options, read_timeout: 5)
    result = response.parsed_response['result'] if response.success?
    return [result, nil] if result

    [nil, ERRORS.fetch(response.code, UNAVAILABLE)]
  rescue URI::InvalidURIError
    [nil, WRONG]
  rescue StandardError
    [nil, UNAVAILABLE]
  end
end
