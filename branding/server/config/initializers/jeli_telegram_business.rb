Rails.application.config.to_prepare do
  Webhooks::TelegramEventsJob.prepend(Jeli::TelegramBusiness::Events)
  Telegram::IncomingMessageService.prepend(Jeli::TelegramBusiness::Incoming)
  Telegram::UpdateMessageService.prepend(Jeli::TelegramBusiness::Edits)
  Channel::Telegram.prepend(Jeli::TelegramBusiness::Channel)
end
