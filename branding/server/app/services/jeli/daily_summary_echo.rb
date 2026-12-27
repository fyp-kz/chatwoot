# Приветствие и автоответ «не на месте» Telegram шлёт от имени владельца: помечаем, чтобы письмо не сочло их ответом.
# ponytail: отложенные сообщения Telegram помечает так же, их не отличить; клиент лишний раз попадёт в ожидающие.
module Jeli::DailySummaryEcho
  private

  def telegram_params_content_attributes
    params.dig(:business_message, :is_from_offline) ? super.merge('telegram_offline' => true) : super
  end
end
