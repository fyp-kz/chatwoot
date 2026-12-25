Rails.application.routes.append do
  get '/chat/:website_token', to: 'jeli/chat_pages#show'
  get '/api/v1/accounts/:account_id/jeli/widget_status', to: 'api/v1/accounts/jeli/start#widget_status'
  post '/api/v1/accounts/:account_id/jeli/whatsapp_request', to: 'api/v1/accounts/jeli/start#whatsapp_request'
end

Rails.application.config.to_prepare do
  Api::V1::Accounts::OnboardingsController.prepend(Jeli::Onboarding)
  Api::V1::Accounts::InboxesController.prepend(Jeli::ChannelErrors)
  Channel::Telegram.prepend(Jeli::ChannelTelegram)
  WidgetsController.include(Jeli::WidgetStatus)

  # Магазину без сайта адрес взять негде, а сток без него не создаёт чат.
  Channel::WebWidget.before_validation(on: :create) { self.website_url = 'https://jeli.kz' if website_url.blank? }
  Inbox.after_create_commit do
    Jeli::Onboarding.finish(account)
    Jeli::Onboarding.fill(account, inbox: self)
  end
  # Поле last_non_activity_message у списка диалогов: слова людей важнее автоответа. Больше этот отбор нигде не используется.
  Message.scope :non_activity_messages, -> { where.not(message_type: %i[activity template]).reorder('created_at desc') }
end

# Каждое открытие без своей переписки создаёт контакт, поэтому предел тот же, что у стокового /widget.
# Считаем по чату: мобильный интернет прячет за одним адресом клиентов разных магазинов.
Rack::Attack.throttle('chat/ip', limit: 200, period: 1.hour) do |req|
  code = Rack::Utils.unescape_path(req.path).force_encoding('UTF-8').scrub('')[%r{\A/chat/([^/.\0]+)}, 1]
  inbox = Channel::WebWidget.find_by(website_token: code)&.inbox if code
  talk = Widget::TokenService.new(token: req.cookies['jeli_chat']).decode_token[:source_id] if inbox
  "#{req.ip}:#{inbox.id}" if inbox && !(talk && inbox.contact_inboxes.exists?(source_id: talk))
end

# Каждый новый номер шлёт письмо команде, а почта у него общая с письмами регистрации.
# Номер кабинета читаем так же, как Rails: «1abc» и «%31» это тоже кабинет 1.
Rack::Attack.throttle('whatsapp_request/account', limit: 10, period: 1.day) do |req|
  Rack::Utils.unescape_path(req.path).scrub('')[%r{\A/api/v1/accounts/([^/]+)/jeli/whatsapp_request}, 1]&.to_i if req.post?
end
