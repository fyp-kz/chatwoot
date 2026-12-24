abort 'Synthetic database required' unless ActiveRecord::Base.connection_db_config.database == 'jeli_telegram_synthetic'

BOT = { id: 777, is_bot: true, first_name: 'Secretary', username: 'synthetic_bot' }.freeze
TOKEN = '777:synthetic'
SENDS = []
EXPIRED = 'Bad Request: reply window expired after 24 hours'

# The compose network is also internal. Fail on any unexpected Bot API method.
module BotAPI
  def get(url, query: {})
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
  sleep 0.25 if File.basename(url) == 'race.jpg' # The other delivery arrives while the first is downloading.
  file = StringIO.new('synthetic media')
  file.define_singleton_method(:original_filename) { File.basename(url) }
  file.define_singleton_method(:content_type) { Marcel::MimeType.for(name: original_filename) }
  file
end

account = Account.create!(name: 'Synthetic')
channel = Channel::Telegram.create!(account: account, bot_token: TOKEN)
INBOX = Inbox.create!(account: account, channel: channel, name: 'Synthetic')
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

def connect(id, owner, enabled = true)
  owner_data = { id: owner, first_name: 'Staff' }
  deliver(event(business_connection: { id: id, user: owner_data, user_chat_id: owner, date: Time.now.to_i, is_enabled: enabled }))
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

check('A reconnect') do
  connect('old', 1)
  original = event(business_message: message(11, 'old', 1, 'before'))
  deliver(original)
  thread = ROWS.last.conversation
  connect('old', 1, false)
  connect('new', 1)
  reply(thread, 'immediate')
  after = receive(11, 'new', 2, 'after')
  deliver(original)
  reply(thread, 'later')
  expect([after.conversation == thread, *SENDS.last(2).pluck(:business_connection_id), ROWS.where(content: 'before').count],
         [true, 'new', 'new', 1])
end

check('A pre-existing connection') do
  row = receive(21, 'legacy', 26, 'legacy')
  connect('replacement', 3)
  connect('legacy', 3, false)
  reply(row.conversation, 'after reconnect')
  expect(SENDS.last[:business_connection_id], 'replacement')
end

connect('two', 2)
check('B separate accounts') do
  one = receive(12, 'new', 3, 'first').conversation
  two = receive(12, 'two', 3, 'second').conversation
  reply(one, 'one')
  reply(two, 'two')
  expect([one != two, *SENDS.last(2).pluck(:business_connection_id)], [true, 'new', 'two'])
end

check('B edit collision') do
  deliver(event(edited_business_message: message(12, 'two', 3, 'corrected')))
  expect(ROWS.where(source_id: '3').pluck(:content), %w[first corrected])
end

staff = { id: 1, first_name: 'Staff', is_bot: false }
check('C bot echo') do
  row = reply(receive(13, 'new', 4, 'question').conversation, 'answer')
  receive(13, 'new', row.source_id.to_i, 'answer', from: staff, sender_business_bot: BOT)
  expect(ROWS.where(content: 'answer').ids, [row.id])
end

check('C echo before send returns') do
  receive(13, 'new', 99, 'pending', from: staff, sender_business_bot: BOT)
  expect(ROWS.where(content: 'pending').count, 0)
end
check('C different bot') do
  row = receive(13, 'new', 100, 'different', from: staff, sender_business_bot: BOT.merge(id: 888))
  expect(row.content, 'different')
end

check('D phone first') do
  before = SENDS.size
  phone = receive(14, 'new', 5, 'phone', from: staff)
  customer = receive(14, 'new', 6, 'customer')
  SendReplyJob.perform_now(phone.id)
  expect([phone.message_type, phone.conversation.contact.name.strip, phone.conversation == customer.conversation, SENDS.size - before],
         ['outgoing', 'Customer14', true, 0])
end

check('E photo') do
  row = receive(15, 'new', 7, photo: [{ file_id: 'photo.jpg' }], caption: 'caption')
  expect([row.content, row.attachments.sole.file_type, row.attachments.sole.file.download], ['caption', 'image', 'synthetic media'])
end
check('E voice') do
  row = receive(15, 'new', 8, voice: { file_id: 'voice.ogg' })
  expect([row.attachments.sole.file_type, row.attachments.sole.file.download], ['audio', 'synthetic media'])
end
check('E sticker') do
  row = receive(15, 'new', 9, sticker: { file_id: 'sticker.webp', thumbnail: { file_id: 'small.jpg' } })
  expect([row.attachments.sole.file.filename.to_s, row.attachments.sole.file.download], ['sticker.webp', 'synthetic media'])
end
check('E stickers without thumbnails') do
  video = receive(15, 'new', 27, sticker: { file_id: 'video.webm', is_video: true })
  animated = receive(15, 'new', 28, sticker: { file_id: 'animated.tgs', is_animated: true })
  expect([video.attachments.sole.file_type, animated.attachments.sole.file_type], %w[video file])
end
check('E edit') do
  row = receive(15, 'new', 10, 'original')
  deliver(event(edited_business_message: message(15, 'new', 10, 'edited')))
  expect(row.reload.content, 'edited')
end
check('E delete and connection notifications') do
  before = ROWS.pluck(:content)
  deliver(event(deleted_business_messages: { business_connection_id: 'new', chat: { id: 15, type: 'private' }, message_ids: [10] }))
  connect('new', 1)
  expect(ROWS.pluck(:content) == before, true)
end
check('E redelivery') do
  update = event(business_message: message(15, 'new', 11, 'once'))
  2.times { deliver(update) }
  expect(ROWS.where(content: 'once').count, 1)
end
check('E concurrent redelivery') do
  update = event(business_message: message(15, 'new', 12, photo: [{ file_id: 'race.jpg' }], caption: 'race'))
  2.times.map { Thread.new { ActiveRecord::Base.connection_pool.with_connection { deliver(update) } } }.each(&:value)
  expect(ROWS.where(content: 'race').count, 1)
end
check('E resolved thread') do
  original = event(business_message: message(19, 'new', 21, 'older'))
  deliver(original)
  row = ROWS.last
  row.conversation.resolved!
  newer = receive(19, 'new', 22, 'next')
  deliver(original)
  deliver(event(edited_business_message: message(19, 'new', 21, 'changed')))
  expect([row.reload.content, row.conversation != newer.conversation, ROWS.where(source_id: '21').count], ['changed', true, 1])
end
check('F failed reply') do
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
check('B direct and business') do
  business = receive(18, 'new', 15, 'business')
  deliver(event(message: message(18, nil, 15, 'direct')))
  direct = ROWS.last
  reply(direct.conversation, 'direct reply')
  expect([business.conversation != direct.conversation, SENDS.last[:business_connection_id]], [true, nil])
end

check('B direct edit') do
  deliver(event(edited_message: message(18, nil, 15, 'direct edited')))
  expect(ROWS.where(source_id: '15').pluck(:content), ['business', 'direct edited'])
end
check('B single conversation lock') do
  INBOX.update!(lock_to_single_conversation: true)
  first = receive(20, 'new', 23, 'locked').conversation
  first.resolved!
  second = receive(20, 'two', 24, 'other').conversation
  again = receive(20, 'new', 25, 'again').conversation
  expect([first != second, again == first], [true, true])
end

Coverage.peek_result.each do |path, data|
  next unless path.end_with?('/jeli/telegram_business.rb')

  lines = data[:lines].compact
  branches = data[:branches].values.flat_map(&:values)
  puts "COVER lines=#{lines.count(&:positive?)}/#{lines.size} branches=#{branches.count(&:positive?)}/#{branches.size}"
end
puts "TOTAL failures=#{@failures}"
exit 1 unless @failures.zero?
