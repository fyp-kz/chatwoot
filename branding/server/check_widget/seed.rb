# Добавка к check_business/stand/seed.rb: русский кабинет, второй чат с формой перед разговором, ключ владельца.
account = Account.first
account.update!(name: 'Магазин Дана', locale: 'ru')
owner = User.find_by!(email: 'owner@jeli.test')
owner.update!(name: 'Дана')
form = Channel::WebWidget.create!(account: account, website_url: ENV.fetch('FRONTEND_URL'), pre_chat_form_enabled: true)
InboxMember.create!(inbox: Inbox.create!(account: account, channel: form, name: 'Форма'), user: owner)
puts "=> #{{ site: Channel::WebWidget.first.website_token, form: form.website_token, owner: owner.access_token.token }.to_json}"
