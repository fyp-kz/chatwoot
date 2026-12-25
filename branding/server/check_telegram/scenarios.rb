abort 'Synthetic database required' unless ActiveRecord::Base.connection_db_config.database == 'jeli_telegram_synthetic'

GROUP = ENV.fetch('GROUP')
BOT = { id: GROUP == 'messages' ? 778 : 777, is_bot: true, first_name: 'Secretary', username: 'synthetic_bot' }.freeze
TOKEN = "#{BOT[:id]}:synthetic"
SENDS = []
EXPIRED = 'Bad Request: reply window expired after 24 hours'

# The compose network is also internal. Fail on any unexpected Bot API method.
module BotAPI
  def get(url, query: {})
    raise 'file lookup inside transaction' if File.basename(url) == 'getFile' && ActiveRecord::Base.connection.transaction_open?

    result = case File.basename(url)
             when 'getMe' then BOT
             when 'getUserProfilePhotos' then { photos: [] }
             when 'getFile' then { file_path: query.fetch(:file_id) }
             else raise 'unexpected GET'
             end
    OpenStruct.new(success?: true, parsed_response: { ok: true, result: result }.deep_stringify_keys)
  end

  def post(url, body: {})
    case File.basename(url)
    when 'deleteWebhook', 'setWebhook' then return OpenStruct.new(success?: true)
    when 'sendMessage' then SENDS << body
    else raise 'unexpected POST'
    end
    if body[:text] == 'expired'
      return OpenStruct.new(success?: false, parsed_response: { 'ok' => false, 'error_code' => 400, 'description' => EXPIRED })
    end

    OpenStruct.new(success?: true, parsed_response: { 'result' => { 'message_id' => 900 + SENDS.size } })
  end
end
HTTParty.singleton_class.prepend(BotAPI)

def Down.download(url)
  raise 'download inside transaction' if ActiveRecord::Base.connection.transaction_open?
  file = StringIO.new('synthetic media')
  file.define_singleton_method(:original_filename) { File.basename(url) }
  file.define_singleton_method(:content_type) { Marcel::MimeType.for(name: original_filename) }
  file
end

if GROUP == 'reconnect'
  channel = Channel::Telegram.find_by!(bot_token: TOKEN)
else
  account = Account.create!(name: 'Synthetic')
  channel = Channel::Telegram.create!(account: account, bot_token: TOKEN)
  Inbox.create!(account: account, channel: channel, name: 'Synthetic')
end
INBOX = channel.inbox
ROWS = INBOX.messages.chat
@failures = 0
@update_id = 100

def check(label)
  evidence = yield
  puts "PASS #{label} #{evidence}"
rescue StandardError => e
  @failures += 1
  puts "FAIL #{label} #{e.class} #{e.message.lines.first.strip} #{e.backtrace.find { |line| line.include?('scenarios.rb') }}"
end

def expect(actual, expected)
  raise "got #{actual.inspect}, expected #{expected.inspect}" unless actual == expected

  actual.inspect
end

def event(**payload)
  { bot_token: TOKEN, telegram: { update_id: @update_id += 1, **payload } }.with_indifferent_access
end

def deliver(update)
  Webhooks::TelegramEventsJob.perform_now(update.deep_dup)
end

def message(chat_id, connection, id, text = nil, **extra)
  chat = { id: chat_id, type: 'private', first_name: "Customer#{chat_id}" }
  { chat: chat, from: chat.except(:type), date: Time.now.to_i, message_id: id, text: text,
    business_connection_id: connection, **extra }.compact
end

def receive(*args, **extra)
  deliver(event(business_message: message(*args, **extra)))
  ROWS.last
end

def reply(conversation, text)
  row = conversation.messages.create!(account: INBOX.account, inbox: INBOX, message_type: :outgoing, content: text)
  SendReplyJob.perform_now(row.id)
  row.reload
end

case GROUP
when 'seed'
  abort 'seed must run on stock' if defined?(Jeli::TelegramBusiness)
  row = receive(11, 'old', 1, 'before', date: 100)
  expect(row.conversation.additional_attributes['business_connection_id'], 'old')
  puts 'PASS stock seed'
when 'reconnect'
  thread = ROWS.sole.conversation
  check('reconnect on stock conversation') do
    after = receive(11, 'new', 2, 'after', date: 200)
    reply(thread, 'later')
    expect([after.conversation == thread, thread.reload.additional_attributes['business_connection_id'],
            SENDS.last.values_at(:chat_id, :business_connection_id)], [true, 'new', [11, 'new']])
  end
  check('reused customer message ID') do
    receive(11, 'new', 1, 'also saved', date: 300)
    expect(thread.messages.where(source_id: '1').pluck(:content), ['before', 'also saved'])
  end
  check('delayed earlier connection') do
    late = receive(11, 'old', 3, 'delayed', date: 250)
    reply(thread, 'after delay')
    expect([late.content, SENDS.last[:business_connection_id]], ['delayed', 'new'])
  end
  check('no connection ID') do
    before = thread.reload.additional_attributes
    deliver(event(message: message(11, nil, 4, 'ordinary')))
    expect([thread.reload.additional_attributes == before, thread.messages.last.content], [true, 'ordinary'])
  end
when 'messages'
  staff = { id: 1, first_name: 'Staff', is_bot: false }
  check('bot echo') do
    row = reply(receive(13, 'new', 4, 'question').conversation, 'answer')
    receive(13, 'new', row.source_id.to_i, 'answer', from: staff, sender_business_bot: BOT)
    expect(ROWS.where(content: 'answer').ids, [row.id])
  end

  check('echo before send returns') do
    receive(13, 'new', 99, 'pending', from: staff, sender_business_bot: BOT)
    expect(ROWS.where(content: 'pending').count, 0)
  end
  check('different bot') do
    row = receive(13, 'new', 100, 'different', from: staff, sender_business_bot: BOT.merge(id: 888))
    expect(row.content, 'different')
  end

  check('phone first') do
    before = SENDS.size
    phone = receive(14, 'new', 5, 'phone', from: staff)
    customer = receive(14, 'new', 6, 'customer')
    SendReplyJob.perform_now(phone.id)
    expect([phone.message_type, phone.conversation.contact.name.strip, phone.conversation == customer.conversation, SENDS.size - before],
           ['outgoing', 'Customer14', true, 0])
  end

  check('photo') do
    row = receive(15, 'new', 7, photo: [{ file_id: 'photo.jpg' }], caption: 'caption')
    expect([row.content, row.attachments.sole.file_type, row.attachments.sole.file.download], ['caption', 'image', 'synthetic media'])
  end
  check('voice') do
    row = receive(15, 'new', 8, voice: { file_id: 'voice.ogg' })
    expect([row.attachments.sole.file_type, row.attachments.sole.file.download], ['audio', 'synthetic media'])
  end
  check('sticker') do
    row = receive(15, 'new', 9, sticker: { file_id: 'sticker.webp', thumbnail: { file_id: 'small.jpg' } })
    expect([row.attachments.sole.file.filename.to_s, row.attachments.sole.file.download], ['sticker.webp', 'synthetic media'])
  end
  check('stickers without thumbnails') do
    video = receive(15, 'new', 27, sticker: { file_id: 'video.webm', is_video: true })
    animated = receive(15, 'new', 28, sticker: { file_id: 'animated.tgs', is_animated: true })
    expect([video.attachments.sole.file_type, animated.attachments.sole.file_type], %w[video file])
  end
  check('edit') do
    row = receive(15, 'new', 10, 'original')
    deliver(event(edited_business_message: message(15, 'new', 10, 'edited')))
    expect(row.reload.content, 'edited')
  end
  check('failed reply') do
    incoming = receive(16, 'new', 13, 'hello', date: 25.hours.ago.to_i)
    incoming.update_column(:created_at, 25.hours.ago)
    row = reply(incoming.conversation, 'expired')
    expect([row.status, row.external_error], ['failed', "400, #{EXPIRED}"])
  end
  check('plain bot') do
    deliver(event(message: message(17, nil, 14, 'regular')))
    row = ROWS.last
    deliver(event(edited_message: message(17, nil, 14, 'updated')))
    reply(row.conversation, 'regular reply')
    expect([row.reload.content, SENDS.last[:chat_id], SENDS.last.key?(:business_connection_id)], ['updated', 17, false])
  end
end

Coverage.peek_result.each do |path, data|
  next unless path.end_with?('/jeli/telegram_business.rb')

  lines = data[:lines].compact
  branches = data[:branches].values.flat_map(&:values)
  puts "COVER #{GROUP} lines=#{lines.count(&:positive?)}/#{lines.size} branches=#{branches.count(&:positive?)}/#{branches.size}"
end
puts "TOTAL #{GROUP} failures=#{@failures}"
exit 1 unless @failures.zero?
