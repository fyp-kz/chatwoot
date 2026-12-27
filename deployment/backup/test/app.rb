# Обычный клиент: вход, диалог, скачивание файла по ссылке из ответа. Только HTTP, без кода приложения.
require 'net/http'
require 'json'
require 'digest'
BASE = 'http://127.0.0.1:3000'.freeze
login = Net::HTTP.post(URI("#{BASE}/auth/sign_in"), { email: 'owner1@jeli.test', password: ENV.fetch('TEST_PASSWORD') }.to_json,
                       'Content-Type' => 'application/json')
abort "вход: #{login.code}" unless login.code == '200'
auth = %w[access-token client uid token-type].to_h { |h| [h, login[h]] }
account = JSON.parse(login.body).dig('data', 'account_id')
api = lambda do |path|
  res = Net::HTTP.get_response(URI("#{BASE}/api/v1/accounts/#{account}/#{path}"), auth)
  abort "#{path}: #{res.code}" unless res.code == '200'
  JSON.parse(res.body)
end
talks = api.call('conversations?status=all')
total = talks.dig('data', 'meta', 'all_count')
talk = talks.dig('data', 'payload').map { |c| c['id'] }.min
link = nil
before = nil
until link
  page = api.call("conversations/#{talk}/messages#{"?before=#{before}" if before}")['payload']
  abort 'в диалоге нет файла' if page.empty?
  link = page.flat_map { |m| m['attachments'] || [] }.first&.fetch('data_url')
  before = page.map { |m| m['id'] }.min
end
res = Net::HTTP.get_response(URI(link))
3.times { res = Net::HTTP.get_response(URI(res['location'])) if res.is_a?(Net::HTTPRedirection) }
abort "файл: #{res.code}" unless res.code == '200'
puts "#{total} #{Digest::MD5.hexdigest(res.body)}"
