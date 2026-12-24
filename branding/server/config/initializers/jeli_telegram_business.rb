Rails.application.config.to_prepare do
  Telegram::IncomingMessageService.prepend(Jeli::TelegramBusiness)
end
