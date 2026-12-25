Rails.application.config.to_prepare do
  Telegram::IncomingMessageService.prepend(Jeli::TelegramBusiness)
  Telegram::UpdateMessageService.prepend(Jeli::TelegramEdit)
  Telegram::SendOnTelegramService.prepend(Jeli::TelegramDelivery)
  Telegram::SendAttachmentsService.prepend(Jeli::TelegramDelivery::Attachments)
  Channel::Telegram.prepend(Jeli::TelegramChannel)

  # Стоковых 3 повторов хватает на 2 минуты, 15 дают около полутора суток.
  Webhooks::TelegramEventsJob.sidekiq_options retry: 15
  Webhooks::TelegramEventsJob.prepend(Jeli::TelegramBusiness::Events)
  Webhooks::TelegramEventsJob.retry_on(Jeli::TelegramBusiness::Events::UnknownBot, wait: 10.seconds, attempts: 4) do
    Rails.logger.warn('Telegram: событие для неизвестного бота')
  end

  Send
