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

  SendReplyJob.rescue_from(Jeli::TelegramDelivery::Unavailable) do |error|
    wait = Jeli::TelegramDelivery.wait(error, executions_for([Jeli::TelegramDelivery::Unavailable]))
    next retry_job(wait: wait) if wait

    Telegram::SendOnTelegramService.new(message: Message.find(arguments.first)).give_up
  end
  # Нет базы: до часа повторяем каждые 30 секунд. Растущие паузы Sidekiq держали бы принятое ещё минуты после её возврата,
  # а ответ сотрудника навсегда остался бы «отправленным». Дальше у приёма остаются повторы Sidekiq.
  [SendReplyJob, Webhooks::TelegramEventsJob].each do |job|
    job.retry_on(ActiveRecord::ConnectionNotEstablished, ActiveRecord::ConnectionFailed, wait: 30.seconds, attempts: 120)
  end
endReplyJob.retry_on(ActiveRecord::ConnectionNotEstablished, ActiveRecord::ConnectionFailed, wait: 30.seconds, attempts: 120)
end
