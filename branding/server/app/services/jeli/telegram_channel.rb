# Пределы времени на все запросы к Telegram из модели канала. Подключение бота: Jeli::ChannelTelegram.
module Jeli::TelegramChannel
  HTTParty = Jeli::TelegramSupport::Http # сток внутри класса найдёт этот клиент раньше общего
end
