# Регистрация без помощи: язык, метки, ошибки, письма и пределы частоты.
# Имя zz_: файл обязан загрузиться после стокового rack_attack.rb, иначе тот вернёт свои пределы.
Rails.application.config.to_prepare do
  Api::V1::AccountsController.prepend(Jeli::Signup)
  DeviseOverrides::ConfirmationsController.prepend(Jeli::SignupConfirmation)
  DeviseOverrides::PasswordsController.prepend(Jeli::SignupPassword)
  Devise::Mailer.prepend(Jeli::SignupMailer)
end

# Прокси перед нами заполняют X-Forwarded-*. Заголовок Forwarded приходит от самого клиента,
# а Rack верит ему первому: одной строкой в запросе обходились все пределы.
Rack::Request.forwarded_priority = [:x_forwarded]

module JeliClientAddress
  # https://www.cloudflare.com/ips-v4 и /ips-v6, сверено 25.12.2026
  CLOUDFLARE = %w[
    173.245.48.0/20 103.21.244.0/22 103.22.200.0/22 103.31.4.0/22 141.101.64.0/18 108.162.192.0/18
    190.93.240.0/20 188.114.96.0/20 197.234.240.0/22 198.41.128.0/17 162.158.0.0/15 104.16.0.0/13
    104.24.0.0/14 172.64.0.0/13 131.0.72.0/22
    2400:cb00::/32 2606:4700::/32 2803:f800::/32 2405:b500::/32 2405:8100::/32 2a06:98c0::/29 2c0f:f248::/32
  ].map { |range| IPAddr.new(range) }.freeze

  # За Cloudflare ip — это адрес самой Cloudflare, общий для чужих людей. Настоящий адрес она пишет
  # в CF-Connecting-IP; верим ему, только когда запрос пришёл от неё, иначе заголовок подделан.
  def ip
    @jeli_ip ||= begin
      peer = super
      cloudflare?(peer) ? real_address : peer
    rescue IPAddr::Error
      peer
    end
  end

  def signup_email
    (params['email'].presence || ActionDispatch::Request.new(env).params['email']).to_s.downcase.gsub(/\s+/, '').presence
  end

  private

  def cloudflare?(peer)
    address = IPAddr.new(peer.to_s).native
    CLOUDFLARE.any? { |range| range.include?(address) }
  end

  # У одного абонента IPv6 целая подсеть /64, поэтому считаем её за один адрес.
  def real_address
    address = IPAddr.new(get_header('HTTP_CF_CONNECTING_IP').to_s.strip).native
    (address.ipv6? ? address.mask(64) : address).to_s
  end
end
Rack::Attack::Request.prepend(JeliClientAddress)

# Мобильный интернет прячет за одним адресом много людей: 30 человек за полчаса с повторами проходят,
# робот упирается в 10 запросов в минуту. Имена стоковые, чтобы заменить стоковые пределы (5 за 30 минут).
{
  'accounts' => %r{\A/api/v[12]/accounts\z}, # v2 тоже умеет регистрировать, в стоке без предела
  'reset_password' => '/auth/password',
  'resend_confirmation' => '/resend_confirmation',
  'resend_confirmation_auth' => '/api/v1/profile/resend_confirmation'
}.each do |name, path|
  address = ->(req) { req.ip if req.post? && path === req.path_without_extensions } # rubocop:disable Style/CaseEquality
  Rack::Attack.throttle("#{name}/ip", limit: 60, period: 30.minutes, &address)
  Rack::Attack.throttle("#{name}/burst", limit: 10, period: 1.minute, &address)
end
Rack::Attack.throttle('accounts/email', limit: 10, period: 1.hour) do |req|
  req.signup_email if req.post? && req.path_without_extensions.match?(%r{\A/api/v[12]/accounts\z})
end
# Подбор пароля к одной почте по-прежнему держит стоковый login/email (10 за 15 минут).
Rack::Attack.throttle('login/ip', limit: 30, period: 5.minutes) do |req|
  req.ip if req.path_without_extensions == '/auth/sign_in' && req.post? && req.params['mfa_token'].blank?
end

JELI_CHAT_BUSY = lambda do |minutes|
  <<~HTML
    <!DOCTYPE html>
    <html lang="ru">
      <head>
        <title>#{I18n.t('jeli.signup.chat_busy_title', locale: :ru)}</title>
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
          body { margin: 0; min-height: 100vh; display: grid; place-content: center; padding: 24px; box-sizing: border-box; text-align: center; font: 17px/1.5 system-ui, sans-serif; color: #1c2024; background: #fff }
          h1 { margin: 0 0 8px; font-size: 24px; line-height: 1.25 }
          p { margin: 0; max-width: 20em }
        </style>
      </head>
      <body>
        <main>
          <h1>#{I18n.t('jeli.signup.chat_busy_title', locale: :ru)}</h1>
          <p>#{I18n.t('jeli.signup.chat_busy', locale: :ru, count: minutes)}</p>
        </main>
      </body>
    </html>
  HTML
end
Rack::Attack.throttled_responder = lambda do |req|
  match = req.env['rack.attack.match_data']
  wait = match[:period] - (match[:epoch_time] % match[:period])
  if req.path.start_with?('/chat/') # это видит клиент магазина, а не программа
    next [429, { 'content-type' => 'text/html; charset=utf-8', 'retry-after' => wait.to_s }, [JELI_CHAT_BUSY.call((wait / 60.0).ceil)]]
  end

  body = { message: I18n.t('jeli.signup.rate_limited', locale: :ru, count: (wait / 60.0).ceil), error_code: 'rate_limited', retry_after: wait }
  [429, { 'content-type' => 'application/json; charset=utf-8', 'retry-after' => wait.to_s }, [body.to_json]]
end
