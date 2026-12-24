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
  Inbox.after_create_commit { Jeli::Onboarding.fill(account, inbox: self) }
end

# Каждое открытие без cookie создаёт контакт, поэтому предел тот же, что у стокового /widget.
Rack::Attack.throttle('chat/ip', limit: 200, period: 1.hour) do |req|
  req.ip if req.path.start_with?('/chat/') && !req.cookies['jeli_chat']
end
