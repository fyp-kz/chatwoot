abort 'Synthetic database required' unless ActiveRecord::Base.connection_db_config.database == 'jeli_telegram_synthetic'

$stdout.sync = true
GROUP = ENV.fetch('GROUP')
BOT = { id: { 'messages' => 778, 'inbound' => 779, 'outbound' => 780, 'channel' => 781 }.fetch(GROUP, 777),
        is_bot: true, first_name: 'Secretary', username: 'synthetic_bot' }.freeze
TOKEN = "#{BOT[:id]}:synthetic"
SENDS = [] # принятые Telegram тексты
CALLS = [] # все запросы: метод, тело
LIMITS = [] # предел ожидания каждого запроса
FAULTS = {} # метод => ->(тело) { ответ, исключение или nil }
NOW = Time.now.to_i # правка хранит дату оригинала, как в Telegram
EXPIRED = 'Bad Request: reply window expired after 24 hours'

# Подмена на уровне запроса: одинаково видит HTTParty стока и клиент оверлея. Незнакомый метод роняет проверку.
module BotAPI
  def self.answer(code, body)
    OpenStruct.new(code: code, success?: code == 200, parsed_response: body.deep_stringify_keys)
  end

  def self.fail(code, description, **parameters)
    answer(code, ok: false, error_code: code, description: description, parameters: parameters)
  end

  def self.call(method, body)
    CALLS << [method, body]
    fault = FAULTS[method]&.call(body)
    return fault if fault

    result = case method
             when 'getMe' then BOT
             when 'getUserProfilePhotos' then { photos: [] }
             when 'getFile' then { file_path: body.fetch(:file_id) }
             when 'deleteWebhook', 'setWebhook' then true
             when 'sendMessage' then { message_id: 900 + (SENDS << body).size, date: Time.now.to_i }
             when 'sendMediaGroup' then JSON.parse(body[:media]).map { { message_id: 5000 + CALLS.size, date: Time.now.to_i } }
             when 'sendDocument' then { message_id: 7000 + CALLS.size, date: Time.now.to_i }
             else raise "unexpected #{method}"
             end
    answer(200, ok: true, result: result)
  end

  def perform(&)
    return super if path.to_s.start_with?('http://127.0.0.1')

    method = File.basename(path.to_s)
    if ActiveRecord::Base.connection.transaction_open? && %w[setWebhook deleteWebhook getMe].exclude?(method)
      raise "#{method} inside transaction"
    end

    LIMITS << [method, options[:open_timeout], options[:read_timeout]]
    BotAPI.call(method, options[:query] || options[:body] || {})
  end
end
HTTParty::Request.prepend(BotAPI)

module DocumentAPI
  def post(url, payload)
    LIMITS << ['sendDocument', options.open_timeout, options.timeout]
    answer = BotAPI.call(File.basename(url), payload.merge(document: payload[:document].original_filename))
    OpenStruct.new(success?: answer.success?, status: answer.code, body: answer.parsed_response.to_json)
  end
end
Faraday::Connection.prepend(DocumentAPI)

def Down.download(url, **)
  raise 'download inside transaction' if ActiveRecord::Base.connection.transaction_open?

  FAULTS['download']&.call(url)
  file = StringIO.new('synthetic media')
  file.define_singleton_method(:original_filename) { File.basename(url) }
  file.define_singleton_method(:content_type) { Marcel::MimeType.for(name: original_filename) }
  file
end

if %w[reconnect live].include?(GROUP)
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
  FAULTS.clear
  [SENDS, CALLS].each(&:clear)
  # runner держит кэш запросов: записанное другим процессом иначе не увидеть.
  evidence = Timeout.timeout(120) { ActiveRecord::Base.uncached { yield } }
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
  { chat: chat, from: chat.except(:type), date: NOW, message_id: id, text: text,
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
    FAULTS['sendMessage'] = ->(body) { BotAPI.fail(400, EXPIRED) if body[:text] == 'expired' }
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
  check('button pressed in a business chat, delivered twice') do
    thread = receive(18, 'new', 15, 'вопрос').conversation
    press = event(callback_query: { id: 'cb18', from: { id: 18, first_name: 'Customer18' }, data: 'Да',
                                    message: message(18, 'new', 16, 'Берёте?', from: BOT) })
    2.times { deliver(press) }
    rows = ROWS.where(content: 'Да')
    expect(rows.map { |row| [row.message_type, row.conversation_id == thread.id, row.sender == thread.contact] }, [['incoming', true, true]])
  end
when 'inbound'
  def later(klass, id)
    Sidekiq::ScheduledSet.new.select { |job| job.item['wrapped'] == klass && job.item['args'].first['arguments'].first == id }
  end

  def run_later(klass, id)
    later(klass, id).map do |job|
      job.delete
      ActiveJob::Base.execute(job.item['args'].first)
      (job.score - Time.now.to_f).round
    end.sum
  end

  # Настоящие соединения с базой в каждом потоке, как в Sidekiq.
  def parallel(updates)
    updates.map { |item| Thread.new { Rails.application.executor.wrap { deliver(item) } } }.each(&:join)
  end

  photo = { photo: [{ file_id: 'photo.jpg' }], caption: 'текст клиента' }.freeze
  wait = 'Файл пока не загрузился из Telegram. Пробуем ещё, он появится здесь сам.'

  check('same update twice') do
    update = event(message: message(101, nil, 1, 'once'))
    2.times { deliver(update) }
    expect(ROWS.where(content: 'once').count, 1)
  end
  check('same update in parallel') do
    FAULTS['getUserProfilePhotos'] = ->(_) { sleep(0.3) && nil }
    parallel([event(message: message(102, nil, 1, 'parallel'))] * 4)
    locks = ActiveRecord::Base.connection.select_value(<<~SQL.squish)
      SELECT count(*) FROM pg_locks JOIN pg_stat_activity USING (pid)
      WHERE locktype = 'advisory' AND granted AND state = 'idle' AND state_change < now() - interval '1 second'
    SQL
    expect([ROWS.where(content: 'parallel').count, locks], [1, 0])
  end
  check('parallel first messages of a new customer') do
    FAULTS['getUserProfilePhotos'] = ->(_) { sleep(0.3) && nil }
    parallel((1..4).map { |id| event(message: message(103, nil, id, "first #{id}")) })
    rows = ROWS.where('content LIKE ?', 'first %')
    expect([rows.count, rows.distinct.reorder(nil).count(:conversation_id)], [4, 1])
  end
  check('different update with a reused message ID') do
    2.times { |index| deliver(event(message: message(101, nil, 77, "reused #{index}"))) }
    expect(ROWS.where(source_id: '77').pluck(:content), ['reused 0', 'reused 1'])
  end
  check('crash right after save still notifies once') do
    crash = true
    notified = []
    Message.prepend(Module.new do
      define_method(:dispatch_create_events) do
        raise 'worker killed' if crash && content == 'crash'

        notified << content
        super()
      end
      private :dispatch_create_events
    end)
    [event(message: message(104, nil, 1, 'crash')), event(edited_message: message(105, nil, 1, 'crash', edit_date: NOW))].each do |update|
      crash = true
      begin
        deliver(update)
      rescue RuntimeError
        crash = false
      end
      2.times { deliver(update) }
    end
    expect([ROWS.where(content: 'crash').count, notified.count('crash')], [2, 2])
  end

  check('file lookup fails, text stays, file comes later once') do
    FAULTS['getFile'] = ->(_) { BotAPI.fail(502, 'Bad Gateway') }
    row = receive(110, nil, 1, **photo)
    before = [row.content, row.attachments.count]
    FAULTS.clear
    jobs = later('Jeli::TelegramFileJob', row.id)
    2.times { jobs.each { |job| ActiveJob::Base.execute(job.item['args'].first) } }
    row.reload
    expect([before, row.content, row.attachments.map { |item| [item.file_type, item.file.download] }],
           [["текст клиента\n\n#{wait}", 0], 'текст клиента', [['image', 'synthetic media']]])
  end
  check('download breaks, later customer edit survives') do
    FAULTS['download'] = ->(_) { raise Errno::ECONNRESET }
    row = receive(110, nil, 2, **photo)
    deliver(event(edited_message: message(110, nil, 2, **photo, caption: 'исправлено', edit_date: Time.now.to_i)))
    edited = row.reload.content
    FAULTS.clear
    run_later('Jeli::TelegramFileJob', row.id)
    row.reload
    expect([edited, row.content, row.attachments.count], ["исправлено\n\n#{wait}", 'исправлено', 1])
  end
  check('agent text around the note survives') do
    FAULTS['getFile'] = ->(_) { BotAPI.fail(500, 'Internal') }
    row = receive(110, nil, 3, **photo)
    row.update!(content: "до #{row.content} после")
    FAULTS.clear
    run_later('Jeli::TelegramFileJob', row.id)
    expect([row.reload.content, row.attachments.count], ['до текст клиента после', 1])
  end
  check('slow file does not hold the text') do
    FAULTS['download'] = ->(_) { sleep 12 }
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    row = receive(110, nil, 4, **photo)
    seconds = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
    expect([seconds < 7, row.content.to_s.start_with?('текст клиента')], [true, true])
  end
  check('too big file') do
    big = { file_id: 'video.mp4', file_size: 25.megabytes }
    row = receive(110, nil, 5, video: big, caption: 'большой')
    expect([row.content, row.attachments.count, CALLS.count { |method, _| method == 'getFile' }, later('Jeli::TelegramFileJob', row.id).size],
           ["большой\n\nФайл не загрузился: он больше 20 МБ, такие Telegram не отдаёт. Попросите прислать файл поменьше или ссылку на него.",
            0, 0, 0])
  end
  check('file rejected for good') do
    FAULTS['getFile'] = ->(_) { BotAPI.fail(400, 'Bad Request: invalid file_id') }
    row = receive(110, nil, 6, **photo)
    expect([row.content, later('Jeli::TelegramFileJob', row.id).size],
           ["текст клиента\n\nФайл не загрузился из Telegram. Попросите прислать его ещё раз.", 0])
  end
  check('file retried for about an hour, then an honest note') do
    FAULTS['getFile'] = ->(_) { BotAPI.fail(502, 'Bad Gateway') }
    row = receive(110, nil, 7, **photo)
    waits = []
    waits << run_later('Jeli::TelegramFileJob', row.id) while waits.size < 20 && later('Jeli::TelegramFileJob', row.id).any?
    expect([waits.size, waits == waits.sort, waits.sum.between?(3000, 4200), row.reload.content],
           [8, true, true, "текст клиента\n\nФайл не загрузился из Telegram. Попросите прислать его ещё раз."])
  end
  check('avatar lookup fails') do
    FAULTS['getUserProfilePhotos'] = ->(_) { raise Net::ReadTimeout }
    deliver(event(message: message(111, nil, 1, 'no avatar')))
    expect(ROWS.where(content: 'no avatar').count, 1)
  end
  check('update survives a long database outage') do
    %w[capsule job_retry].each { |file| require "sidekiq/#{file}" }
    Sidekiq.default_configuration[:max_retries] = YAML.load(ERB.new(Rails.root.join('config/sidekiq.yml').read).result)[:max_retries]
    Webhooks::TelegramEventsJob.perform_later('bot_token' => 'outage')
    entry = Sidekiq::Queue.new('default').find { |job| job.item['args'].to_json.include?('"outage"') }
    payload = entry.item
    entry.delete
    retrier = Sidekiq::JobRetry.new(Sidekiq.default_configuration.default_capsule)
    seconds = 0
    loop do
      retrier.send(:process_retry, nil, payload, 'default', ActiveRecord::ConnectionNotEstablished.new('down'))
      job = Sidekiq::RetrySet.new.find { |item| item.jid == payload['jid'] } || break
      seconds += job.score - Time.now.to_f
      payload = job.item
      job.delete
    end
    raise "gives up after #{seconds.round} s" if seconds < 12.hours

    "#{(seconds / 3600).round} h"
  end
  check('event before the channel is committed') do
    update = event(message: message(112, nil, 1, 'early')).merge(bot_token: '999:early')
    deliver(update)
    expect(Sidekiq::ScheduledSet.new.count { |job| job.item['args'].to_json.include?('999:early') }, 1)
  end

  check('edit before the original') do
    deliver(event(edited_message: message(120, nil, 1, 'новый', edit_date: NOW + 2)))
    early = ROWS.last&.content
    deliver(event(edited_message: message(120, nil, 1, 'промежуточный', edit_date: NOW + 1)))
    deliver(event(message: message(120, nil, 1, 'старый')))
    rows = INBOX.contact_inboxes.find_by!(source_id: '120').conversations.flat_map(&:messages).select(&:incoming?)
    expect([early, rows.map(&:content)], ['новый', ['новый']])
  end
  check('edit in an earlier conversation') do
    row = receive(121, nil, 1, 'до правки')
    row.conversation.resolved!
    other = receive(121, nil, 2, 'новый диалог')
    deliver(event(edited_message: message(121, nil, 1, 'после правки', date: NOW, edit_date: Time.now.to_i)))
    expect([row.conversation_id == other.conversation_id, INBOX.messages.where(source_id: '1', content: 'после правки').count], [false, 1])
  end
  check('edit picks its own message among equal IDs') do
    now = Time.now.to_i
    old = receive(123, 'old', 5, 'старое подключение', date: now - 500)
    new = receive(123, 'new', 5, 'новое подключение', date: now)
    deliver(event(edited_business_message: message(123, 'old', 5, 'правка', date: now - 500, edit_date: now)))
    expect([old, new].map { |row| row.reload.content }, ['правка', 'новое подключение'])
  end
  check('failed edit is retried, late old edit does not win') do
    row = receive(122, nil, 1, 'исходный')
    edits = %w[первая вторая].each_with_index.map do |text, index|
      event(edited_message: message(122, nil, 1, text, edit_date: NOW + index + 1))
    end
    down = true
    Message.prepend(Module.new do
      define_method(:update!) { |*args, **opts| down ? raise(ActiveRecord::ConnectionNotEstablished) : super(*args, **opts) }
    end)
    waiting = -> { Sidekiq::ScheduledSet.new.count { |job| job.item['wrapped'] == 'Webhooks::TelegramEventsJob' } }
    before = waiting.call
    begin
      deliver(edits.last)
    rescue ActiveRecord::ConnectionNotEstablished
      nil # сток падает: повтор остаётся за Sidekiq
    end
    retried = waiting.call == before + 1
    down = false
    edits.reverse_each { |edit| deliver(edit) }
    expect([retried, row.reload.content], [true, 'вторая'])
  end
  check('unknown content is named') do
    poll = receive(130, nil, 1, poll: { question: 'Когда?', options: [{ text: 'Утром' }, { text: 'Вечером' }] })
    dice = receive(130, nil, 2, dice: { emoji: '🎲', value: 4 })
    story = receive(130, nil, 3, story: { id: 1 })
    other = receive(130, nil, 4, brand_new_type: { id: 1 })
    circle = receive(130, nil, 5, video_note: { file_id: 'circle.mp4' })
    sticker = receive(130, nil, 6, sticker: { file_id: 'sticker.webp', thumbnail: { file_id: 'small.jpg' } })
    expect([poll, dice, story, other].map(&:content) + [circle, sticker].map { |row| [row.content, row.attachments.first&.file_type] },
           ['[Опрос] Когда? Утром / Вечером', '[🎲] Выпало: 4', '[История] Посмотреть её можно только в Telegram.',
            '[Такое сообщение Jeli пока не показывает] Попросите написать словами или прислать файлом.', [nil, 'video'], [nil, 'image']])
  end
when 'outbound'
  user = User.new(name: 'Agent', email: 'agent@example.invalid', password: 'Synthetic-1!')
  user.skip_confirmation!
  user.save!
  AccountUser.create!(account: INBOX.account, user: user, role: :administrator)
  define_singleton_method(:cabinet_retry) do |row|
    http = ActionDispatch::Integration::Session.new(Rails.application)
    http.post("/api/v1/accounts/#{row.account_id}/conversations/#{row.conversation.display_id}/messages/#{row.id}/retry",
              headers: { api_access_token: user.access_token.token }, as: :json)
    raise "retry #{http.response.status}" unless http.response.successful?

    SendReplyJob.perform_now(row.id)
    row.reload
  end

  def outgoing(chat_id, text, *files)
    thread = receive(chat_id, nil, chat_id, 'вопрос').conversation
    row = thread.messages.new(account: INBOX.account, inbox: INBOX, message_type: :outgoing, content: text)
    files.each do |name|
      type = name.end_with?('.jpg') ? :image : :file
      row.attachments.new(account: INBOX.account, file_type: type, file: { io: StringIO.new(name), filename: name })
    end
    row.save!
    row
  end

  def attempt(row)
    SendReplyJob.perform_now(row.id)
    row.reload
  rescue StandardError => e
    @raised = e.class
    row.reload
  end

  # Повторы, которые очередь сделала бы сама: возвращает паузы в секундах.
  def drain(row)
    waits = []
    while waits.size < 20
      jobs = Sidekiq::ScheduledSet.new.select do |job|
        data = job.item['args'].first
        job.item['wrapped'] == 'SendReplyJob' && data['arguments'] == [row.id] && data['executions'].positive?
      end
      break if jobs.empty?

      jobs.each do |job|
        waits << (job.score - Time.now.to_f).round
        job.delete
        ActiveJob::Base.execute(job.item['args'].first)
      end
    end
    row.reload
    waits
  end

  delivered = ->(method) { CALLS.select { |name, _| name == method }.map(&:last) }

  check('rejected picture: cabinet retry sends only the picture') do
    row = outgoing(201, 'цена 5000', 'a.jpg')
    FAULTS['sendMediaGroup'] = ->(_) { BotAPI.fail(400, 'Bad Request: wrong type of the web page content') }
    attempt(row)
    failed = [row.status, row.external_error]
    FAULTS.clear
    cabinet_retry(row)
    expect([failed, SENDS.size, delivered.call('sendMediaGroup').size, row.status, row.source_id.present?],
           [['failed', 'Часть сообщения клиент уже получил, остальное не ушло. 400, Bad Request: wrong type of the web page content'],
            1, 2, 'sent', true])
  end
  check('second of three documents fails, nothing repeats') do
    row = outgoing(202, 'договор', '1.pdf', '2.pdf', '3.pdf')
    FAULTS['sendDocument'] = ->(body) { BotAPI.fail(413, 'Request Entity Too Large') if body[:document] == '2.pdf' }
    attempt(row)
    status = row.status
    FAULTS.clear
    cabinet_retry(row)
    expect([status, SENDS.size, delivered.call('sendDocument').pluck(:document), row.status], ['failed', 1, %w[1.pdf 2.pdf 2.pdf 3.pdf], 'sent'])
  end
  check('more than ten pictures') do
    attempt(outgoing(203, nil, *(1..11).map { |index| "#{index}.jpg" }))
    expect(delivered.call('sendMediaGroup').map { |body| JSON.parse(body[:media]).size }, [10, 1])
  end
  check('429 waits as long as Telegram asks') do
    row = outgoing(204, 'после паузы')
    FAULTS['sendMessage'] = ->(_) { BotAPI.fail(429, 'Too Many Requests: retry after 40', retry_after: 40) }
    attempt(row)
    FAULTS.clear
    waits = drain(row)
    expect([waits.size, waits.first.to_i.between?(38, 41), SENDS.size, row.status, row.source_id.present?], [1, true, 1, 'sent', true])
  end
  check('429 for hours fails at once') do
    row = outgoing(205, 'надолго')
    FAULTS['sendMessage'] = ->(_) { BotAPI.fail(429, 'Too Many Requests', retry_after: 7200) }
    attempt(row)
    expect([row.status, drain(row)], ['failed', []])
  end
  { '502' => ->(_) { BotAPI.fail(502, 'Bad Gateway') }, 'timeout' => ->(_) { raise Net::ReadTimeout },
    'dropped connection' => ->(_) { raise Errno::ECONNRESET } }.each_with_index do |(name, fault), index|
    check("#{name}: one retry is enough") do
      row = outgoing(210 + index, 'дойдёт')
      FAULTS['sendMessage'] = fault
      attempt(row)
      FAULTS.clear
      drain(row)
      expect([SENDS.size, row.status, row.source_id.present?], [1, 'sent', true])
    end
    check("#{name}: never silently sent") do
      row = outgoing(220 + index, 'не дойдёт')
      FAULTS['sendMessage'] = fault
      attempt(row)
      waits = drain(row)
      expect([waits.size, row.status, row.external_error],
             [5, 'failed', 'Telegram не принял сообщение после нескольких попыток. Нажмите «Повторить» позже.'])
    end
  end
  # Настоящее удаление из кабинета: текст заменён заглушкой, файлы стёрты.
  define_singleton_method(:cabinet_delete) do |row|
    http = ActionDispatch::Integration::Session.new(Rails.application)
    http.delete("/api/v1/accounts/#{row.account_id}/conversations/#{row.conversation.display_id}/messages/#{row.id}",
                headers: { api_access_token: user.access_token.token }, as: :json)
    raise "delete #{http.response.status}" unless http.response.successful?
  end
  check('reply deleted while a retry is pending never goes out') do
    rows = [outgoing(240, 'ошибочная цена'), outgoing(241, 'счёт', 'bill.pdf')]
    FAULTS['sendMessage'] = ->(_) { BotAPI.fail(502, 'Bad Gateway') }
    rows.each { |row| attempt(row) }
    rows.each { |row| cabinet_delete(row) }
    FAULTS.clear
    waits = rows.map { |row| drain(row).size }
    expect([waits, SENDS, delivered.call('sendDocument'), rows.map { |row| [row.deleted, row.external_error] }], [[1, 1], [], [], [[true, nil]] * 2])
  end
  check('reply deleted during a rejected send stays deleted') do
    row = outgoing(242, 'ошибочная цена')
    FAULTS['sendMessage'] = lambda do |_|
      Thread.new { cabinet_delete(Message.find(row.id)) }.join
      BotAPI.fail(400, 'Bad Request')
    end
    attempt(row)
    expect([row.deleted, row.status, row.external_error], [true, 'sent', nil])
  end
  check('document upload times out after the text') do
    row = outgoing(230, 'счёт', 'bill.pdf')
    FAULTS['sendDocument'] = ->(_) { raise Faraday::TimeoutError }
    attempt(row)
    FAULTS.clear
    drain(row)
    expect([SENDS.size, delivered.call('sendDocument').size, row.status, row.source_id.present?], [1, 2, 'sent', true])
  end
  check('database dies between send and save') do
    row = outgoing(231, 'один раз')
    down = false
    ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.prepend(Module.new do
      define_method(:log) { |*args, **opts, &block| down ? raise(ActiveRecord::ConnectionNotEstablished) : super(*args, **opts, &block) }
      private :log
    end)
    FAULTS['sendMessage'] = ->(_) { (down = true) && nil }
    begin
      SendReplyJob.perform_now(row.id)
    rescue ActiveRecord::ActiveRecordError
      nil
    end
    FAULTS.clear
    down = false
    drain(row)
    SendReplyJob.perform_now(row.id)
    expect([SENDS.size, row.reload.source_id.present?], [1, true])
  end
  check('connection killed during send: lock is not kept, nothing repeats') do
    row = outgoing(234, 'обрыв базы')
    FAULTS['sendMessage'] = lambda do |_|
      pid = ActiveRecord::Base.connection.select_value('SELECT pg_backend_pid()')
      Thread.new { Rails.application.executor.wrap { ActiveRecord::Base.connection.execute("SELECT pg_terminate_backend(#{pid})") } }.join
      nil
    end
    attempt(row)
    FAULTS.clear
    drain(row)
    Thread.new { Rails.application.executor.wrap { SendReplyJob.perform_now(row.id) } }.join
    expect([SENDS.size, row.reload.source_id.present?], [1, true])
  end
  check('job repeated after the worker was killed') do
    row = outgoing(232, 'текст', 'a.jpg')
    FAULTS['sendMediaGroup'] = ->(_) { raise Interrupt }
    begin
      SendReplyJob.perform_now(row.id)
    rescue Interrupt
      FAULTS.clear
    end
    2.times { SendReplyJob.perform_now(row.id) }
    expect([SENDS.size, delivered.call('sendMediaGroup').size, row.reload.status], [1, 2, 'sent'])
  end
  check('reply waits for the database') do
    row = outgoing(233, 'подождёт')
    down = true
    Message.singleton_class.prepend(Module.new do
      define_method(:find) { |*args| down ? raise(ActiveRecord::ConnectionNotEstablished) : super(*args) }
    end)
    attempt(row)
    down = false
    drain(row)
    expect([SENDS.size, row.status, row.source_id.present?], [1, 'sent', true])
  end
when 'live'
  # Настоящие puma и sidekiq в production. Сети наружу нет: Telegram недоступен целиком.
  check('real server and worker, Telegram unreachable, same update three times') do
    Sidekiq.redis { |conn| conn.call('FLUSHDB') }
    pids = [%w[rails server -p 3000], %w[sidekiq -C config/sidekiq.yml]].map do |command|
      Process.spawn('bundle', 'exec', *command, %i[out err] => ['/tmp/live.log', 'a'])
    end
    begin
      TCPSocket.new('127.0.0.1', 3000).close
    rescue SystemCallError
      sleep 1
      retry
    end
    body = event(message: message(401, nil, 1, photo: [{ file_id: 'photo.jpg' }], caption: 'живой текст'))[:telegram].to_json
    codes = Array.new(3) do
      Net::HTTP.post(URI("http://127.0.0.1:3000/webhooks/telegram/#{TOKEN}"), body, 'Content-Type' => 'application/json').code
    end
    saved = ROWS.where('content LIKE ?', 'живой текст%')
    60.times { saved.reload.any? ? break : sleep(1) }
    sleep 5
    expect([codes, saved.reload.map(&:content)],
           [%w[200] * 3, ["живой текст\n\nФайл пока не загрузился из Telegram. Пробуем ещё, он появится здесь сам."]])
  rescue StandardError
    puts File.read('/tmp/live.log').last(3000)
    puts [Sidekiq::Queue.all.to_h { |queue| [queue.name, queue.size] }, Sidekiq::RetrySet.new.map { |job| job.item.slice('wrapped', 'error_class', 'error_message') }].inspect
    raise
  ensure
    pids&.each { |pid| Process.kill('TERM', pid) }
  end
when 'channel'
  account = INBOX.account
  user = User.new(name: 'Owner', email: 'owner@example.invalid', password: 'Synthetic-1!')
  user.skip_confirmation!
  user.save!
  AccountUser.create!(account: account, user: user, role: :administrator)
  # Как в кабинете: код ответа, текст для человека, остался ли канал в базе.
  define_singleton_method(:connect) do |token|
    http = ActionDispatch::Integration::Session.new(Rails.application)
    http.post("/api/v1/accounts/#{account.id}/inboxes", params: { name: 'New', channel: { type: 'telegram', bot_token: token } },
                                                       headers: { api_access_token: user.access_token.token }, as: :json)
    [http.response.status, http.response.parsed_body['message'], Channel::Telegram.exists?(bot_token: token.strip)]
  rescue StandardError => e
    [e.class.name, nil, Channel::Telegram.exists?(bot_token: token.strip)]
  end
  busy = 'Telegram сейчас не отвечает, бот не подключён. С токеном всё может быть в порядке: попробуйте через минуту.'
  wrong = 'Telegram не узнал токен. Скопируйте его в @BotFather целиком и вставьте ещё раз.'

  check('webhook refused: no channel') do
    FAULTS['setWebhook'] = ->(_) { BotAPI.fail(502, 'Bad Gateway') }
    expect(connect('801:a'), [422, busy, false])
  end
  check('webhook timed out: no channel') do
    FAULTS['setWebhook'] = ->(_) { raise Net::ReadTimeout }
    expect(connect('802:a'), [422, busy, false])
  end
  check('temporary failure is not a wrong token') do
    FAULTS['getMe'] = ->(_) { BotAPI.fail(502, 'Bad Gateway') }
    first = connect('803:a')
    FAULTS['getMe'] = ->(_) { raise Net::OpenTimeout }
    expect([first, connect('803:b')], [[422, busy, false]] * 2)
  end
  check('wrong token') do
    FAULTS['getMe'] = ->(_) { BotAPI.fail(401, 'Unauthorized') }
    expect(connect('804:a'), [422, wrong, false])
  end
  check('good token with spaces around') { expect(connect(" 805:a\n"), [200, nil, true]) }
  check('unrelated save keeps a working channel') do
    FAULTS['setWebhook'] = ->(_) { raise Net::ReadTimeout }
    channel.update!(bot_name: 'renamed')
    expect([channel.reload.bot_name, CALLS.map(&:first).include?('deleteWebhook')], ['renamed', false])
  end
  check('changed token with a dead Telegram is refused') do
    FAULTS['setWebhook'] = ->(_) { raise Net::ReadTimeout }
    error = begin
      channel.update!(bot_token: '806:a')
    rescue ActiveRecord::RecordInvalid => e
      e.record.errors.full_messages.first
    end
    expect([error, channel.reload.bot_token], [busy, TOKEN])
  end
  check('silent Telegram does not hold the request') do
    server = TCPServer.new('127.0.0.1', 0)
    silent = Channel::Telegram.new(account: account, bot_token: '807:a')
    silent.define_singleton_method(:telegram_api_url) { "http://127.0.0.1:#{server.addr[1]}" }
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    Timeout.timeout(9) { silent.valid? }
    server.close
    expect([(Process.clock_gettime(Process::CLOCK_MONOTONIC) - start) < 7, silent.errors.full_messages], [true, [busy]])
  end
  check('every Bot API call has a limit') do
    LIMITS.clear
    thread = receive(301, nil, 1, photo: [{ file_id: 'photo.jpg' }]).conversation
    row = thread.messages.new(account: account, inbox: INBOX, message_type: :outgoing, content: 'всё')
    { 'a.jpg' => :image, 'b.pdf' => :file }.each do |name, type|
      row.attachments.new(account: account, file_type: type, file: { io: StringIO.new(name), filename: name })
    end
    row.save!
    SendReplyJob.perform_now(row.id)
    connect('808:a')
    unlimited = LIMITS.reject do |method, open, read|
      open.to_i.between?(1, 10) && read.to_i.between?(1, method == 'sendDocument' ? 120 : 60)
    end
    expect([unlimited, LIMITS.map(&:first).uniq.sort - ['deleteWebhook']],
           [[], %w[getFile getMe getUserProfilePhotos sendDocument sendMediaGroup sendMessage setWebhook]])
  end
end

Coverage.peek_result.each do |path, data|
  next unless path.include?('/jeli/telegram_')

  lines = data[:lines].compact
  branches = data[:branches].values.flat_map(&:values)
  puts "COVER #{GROUP} #{File.basename(path)} lines=#{lines.count(&:positive?)}/#{lines.size} branches=#{branches.count(&:positive?)}/#{branches.size}"
end
puts "TOTAL #{GROUP} failures=#{@failures} eager_load=#{Rails.application.config.eager_load}"
exit 1 unless @failures.zero?
