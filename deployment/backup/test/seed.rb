# Выдуманные кабинеты. Обращения к Telegram отключены: сети в проверке нет.
class Channel::Telegram
  def ensure_valid_bot_token = nil
  def setup_telegram_webhook = nil
end
TEXTS = ['Сәлеметсіз бе, жеткізу бар ма?', "Адрес:\n\tАбая 10, \\кв 5\\", "Цена 5 000 ₸? 'скидка' \"есть\"", '😀 рахмет', '\N', '\.'].freeze
4.times do |a|
  account = Account.create!(name: "Магазин #{a}", locale: 'ru')
  user = User.new(name: "Владелец #{a}", email: "owner#{a}@jeli.test", password: ENV.fetch('TEST_PASSWORD'))
  user.skip_confirmation!
  user.save!
  AccountUser.create!(account: account, user: user, role: :administrator)
  channel = Channel::Telegram.create!(account: account, bot_token: "#{a}00:synthetic", bot_name: "shop#{a}")
  inbox = Inbox.create!(account: account, channel: channel, name: "Telegram #{a}")
  InboxMember.create!(inbox: inbox, user: user)
  talks = Array.new(25) do |c|
    contact = Contact.create!(account: account, name: "Клиент #{c}", phone_number: "+7700#{a}#{c.to_s.rjust(6, '0')}")
    link = ContactInbox.create!(contact: contact, inbox: inbox, source_id: (c + 1).to_s)
    Conversation.create!(account: account, inbox: inbox, contact: contact, contact_inbox: link)
  end
  now = Time.current
  rows = Array.new(2000) do |m|
    talk = talks[m % talks.size]
    { account_id: account.id, inbox_id: inbox.id, conversation_id: talk.id, message_type: m % 2, sender_type: 'Contact',
      sender_id: talk.contact_id, content: "#{TEXTS[m % TEXTS.size]} #{m}", source_id: m.to_s, created_at: now + m, updated_at: now + m }
  end
  Message.insert_all!(rows)
  Message.where(account: account).order(:id).limit(100).each_with_index do |message, i|
    file = message.attachments.new(account_id: account.id, file_type: :file)
    file.file.attach(io: StringIO.new("#{i}\n" + SecureRandom.random_bytes(1000 + (i * 2000))), filename: "чек #{i}.pdf", content_type: 'application/pdf')
    file.save!
  end
end
# Их удаляет writer.rb, пока идёт копия.
400.times { |i| ActiveStorage::Blob.create_and_upload!(io: StringIO.new("junk #{i}"), filename: 'junk.txt') }
