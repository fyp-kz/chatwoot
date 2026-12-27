# Вторая половина signup.sh, выполняется внутри приложения стенда. tag и pass подставляет signup.sh.
def check(name, got, want)
  puts(got == want ? "ok    #{name}" : "FAIL  #{name}: ждали #{want.inspect}, получили #{got.inspect}")
end

account = User.find_by!(email: "#{tag}@gmail.com").accounts.first
check('кабинет русский, имя не из домена почты', [account.locale, account.name], ['ru', 'Мой кабинет'])
check('метки сохранены, чужие ключи отброшены', account.custom_attributes,
      { 'onboarding_step' => 'account_details', 'signup_attribution' => { 'utm_source' => 'insta', 'utm_campaign' => 'x' * 200, 'lang' => 'kk' } })

# Настоящие запросы к работающему серверу. Так же приходит запрос на рабочем сервере: прокси рядом,
# в X-Forwarded-For последний адрес Cloudflare.
PEER = '104.16.0.1'.freeze
def post(path, body, peer:, client: nil)
  headers = { 'Content-Type' => 'application/json', 'X-Forwarded-For' => peer, 'CF-Connecting-IP' => client }.compact
  Net::HTTP.start('localhost', 3000) { |http| http.post(path, body.to_json, headers) }.code.to_i
end
nobody = { email: "#{tag}-nobody@gmail.com" }
flood = ->(peer, client) { (1..12).map { |i| post('/resend_confirmation', { email: "#{tag}-f#{i}@gmail.com" }, peer: peer, client: client[i]) }.last }

check('Cloudflare: один человек упирается в предел', flood.call(PEER, ->(_) { '203.0.113.1' }), 429)
check('Cloudflare: сосед за тем же узлом не заперт', post('/resend_confirmation', nobody, peer: PEER, client: '203.0.113.2'), 200)
check('не Cloudflare: подделанный CF-Connecting-IP не помогает', flood.call('203.0.113.3', ->(i) { "198.51.100.#{i}" }), 429)
check('не Cloudflare в конце цепочки: тоже', flood.call('104.16.0.1, 203.0.113.4', ->(i) { "198.51.100.#{i}" }), 429)

address = lambda do |peer, client|
  Rack::Attack::Request.new(Rack::MockRequest.env_for('/', 'REMOTE_ADDR' => '10.0.0.2', 'HTTP_X_FORWARDED_FOR' => peer, 'HTTP_CF_CONNECTING_IP' => client)).ip
end
check('мусор в CF-Connecting-IP: берём адрес узла', [address.call(PEER, 'abc'), address.call(PEER, nil)], [PEER, PEER])
check('IPv6 считаем подсетью /64', address.call('2606:4700::1', '2001:db8:1:2:3:4:5:6'), '2001:db8:1:2::')

# 30 человек за полчаса, не всплеск: больше десяти в минуту получают 429, это проверяет signup.sh.
# Минуты не ждём: после каждых десяти стираем только минутный счётчик, получасовой копится.
codes = (1..30).flat_map do |i|
  Rack::Attack.cache.store.delete_matched('rack::attack:*/burst:203.0.113.9') if (i % 10).zero?
  person = { email: "#{tag}-p#{i}@gmail.com", password: pass }
  ['/api/v1/accounts.json', '/auth/sign_in', '/resend_confirmation', '/auth/password'].map { |path| [path, post(path, person, peer: PEER, client: '203.0.113.9')] }
end
check('30 человек за полчаса с одного адреса: регистрация, вход, повтор письма, новый пароль', codes.tally,
      { ['/api/v1/accounts.json', 200] => 30, ['/auth/sign_in', 401] => 30, ['/resend_confirmation', 200] => 30, ['/auth/password', 200] => 30 })
check('подбор пароля к одной почте', (1..11).map { |i| post('/auth/sign_in', { email: "#{tag}@gmail.com", password: "bad#{i}" }, peer: "203.0.113.#{20 + i}") }.last, 429)
check('перебор одной почты в регистрации', (1..11).map { |i| post('/api/v1/accounts', { email: "#{tag}@gmail.com", password: 'x' }, peer: "203.0.113.#{40 + i}") }.last, 429)

# Капча (саму форму смотрит errors.mjs) и закрытая регистрация: подмена только в этом процессе, настройки стенда не трогаем.
$captcha = $closed = false
GlobalConfigService.singleton_class.prepend(Module.new do
  def load(key, default) = key == 'HCAPTCHA_SERVER_KEY' && $captcha ? 'test' : super
  def account_signup_enabled? = !$closed && super
end)
HTTParty.define_singleton_method(:post) do |_url, options|
  raise Net::OpenTimeout if options[:body][:response] == 'down'

  Struct.new(:success?, :parsed_response).new(true, { 'success' => options[:body][:response] == 'good' })
end
require 'action_dispatch/testing/integration'
app = ActionDispatch::Integration::Session.new(Rails.application)
inside = lambda do |answer|
  app.post('/api/v1/accounts.json', params: { email: "#{tag}-captcha@gmail.com", password: pass, h_captcha_client_response: answer }, as: :json)
  [app.response.status, app.response.parsed_body['error_code']]
end
app.post('/api/v1/accounts.json', params: { email: "#{tag}@romashka.example", password: pass, account_name: 'Romashka' }, as: :json)
check('название как у домена почты остаётся', User.find_by!(email: "#{tag}@romashka.example").accounts.first.name, 'Romashka')

link = account.administrators.first.send(:set_reset_password_token)
renew = lambda do |password|
  app.put('/auth/password', params: { reset_password_token: link, password: password, password_confirmation: password }, as: :json)
  [app.response.status, *app.response.parsed_body.values_at('error_code', 'message')]
end
check('новый пароль слабый: один понятный текст', renew.call('abcdef'), [422, 'weak_password', I18n.t('jeli.signup.weak_password', locale: :ru)])
check('та же ссылка после отказа работает', renew.call(pass).first, 200)

$captcha = true
check('капча включена: пусто, неверно, hCaptcha молчит', [nil, 'bad', 'down'].map { |answer| inside.call(answer) }, [[422, 'captcha']] * 3)
check('капча включена: верный ответ проходит', inside.call('good'), [200, nil])
$captcha = false
$closed = true
check('регистрация закрыта', inside.call(nil), [404, 'signup_disabled'])

owner = account.administrators.first
owner.update!(name: 'Айгуль')
account.update!(name: 'Цветы у дома')
AgentBuilder.new(email: "#{tag}-invited@gmail.com", name: 'Дана', inviter: owner, account: account).perform
puts 'done'
