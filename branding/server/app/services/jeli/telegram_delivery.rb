# Ответ клиенту по частям: текст, альбомы, документы. Отправленное помним, повтор шлёт только остаток.
module Jeli::TelegramDelivery
  module Attachments
    HTTParty = Jeli::TelegramSupport::Http # сток внутри класса найдёт этот клиент раньше общего

    private

    def multipart_post_connection
      super.tap { |connection| connection.options.update(open_timeout: 5, timeout: 120) }
    end
  end

  class Rejected < StandardError; end

  class Unavailable < StandardError
    attr_reader :retry_after

    def initialize(message = nil, retry_after: 0)
      super(message)
      @retry_after = retry_after.to_i
    end
  end

  WAITS = [5, 20, 60, 120, 300].freeze
  MAX_WAIT = 600 # Telegram просит ждать дольше: честнее сразу показать ошибку
  UNAVAILABLE = 'Telegram не принял сообщение после нескольких попыток. Нажмите «Повторить» позже.'.freeze

  # Пауза перед следующей попыткой или nil, если пора сдаться.
  def self.wait(error, count)
    [WAITS[count - 1], error.retry_after].max if count <= WAITS.size && error.retry_after <= MAX_WAIT
  end

  def give_up(reason = UNAVAILABLE)
    # Удалили во время отправки: запись ошибки стёрла бы отметку об удалении и вернула кнопку «Повторить».
    return if message.reload.deleted

    reason = "Часть сообщения клиент уже получил, остальное не ушло. #{reason}" if sent.any?
    Messages::StatusUpdateService.new(message, 'failed', reason).perform
  end

  private

  def perform_reply
    Jeli::TelegramSupport.lock("send:#{message.id}") do
      message.reload
      next if message.source_id.present? || message.deleted # удалили, пока ждали повтора

      source_id = parts.map { |key, request| sent[key] || deliver(key, request) }.last
      next unless source_id

      message.update!(source_id: source_id, **(message.failed? ? { status: :sent, external_error: nil } : {}))
    end
  rescue Rejected => e
    give_up(e.message)
  end

  def parts
    chat = channel.chat_id(message)
    reply_to = channel.reply_to_message_id(message)
    files = Telegram::SendAttachmentsService.new(message: message)
    list = []
    if message.outgoing_content.present?
      list << ['text', lambda {
        channel.send(:message_request, chat, message.outgoing_content, channel.send(:reply_markup, message), reply_to,
                     business_connection_id: channel.business_connection_id(message))
      }]
    end
    files.send(:group_attachments_by_type).each do |type, items|
      items.each_slice(type == :document ? 1 : 10) do |slice| # больше 10 в альбом Telegram не берёт
        list << [slice.map { |item| item[:attachment].id }.join(','), lambda {
          type == :document ? files.send(:document_request, chat, slice.first, reply_to) : files.send(:media_group_request, chat, slice, reply_to)
        }]
      end
    end
    list
  end

  def deliver(key, request)
    response = request.call
    body = response.parsed_response
    body = {} unless body.is_a?(Hash)
    return remember(key, Array.wrap(body['result']).first) if response.success?

    code = (body['error_code'] || response.code).to_i
    raise Rejected, "#{code}, #{body['description']}" if code.between?(400, 499) && code != 429

    raise Unavailable.new(code.to_s, retry_after: body.dig('parameters', 'retry_after'))
  rescue Rejected, Unavailable
    raise
  rescue StandardError => e
    Rails.logger.error("Telegram: сообщение #{message.id} не отправлено: #{e.class}")
    raise Unavailable, e.class.name
  end

  def remember(key, result)
    sent[key] = result['message_id']
    Jeli::TelegramSupport.mark(message, telegram_sent: sent)
    sent[key]
  rescue ActiveRecord::ActiveRecordError
    # База упала сразу после отправки: запомним в Redis, иначе повтор отправит часть второй раз.
    Redis::Alfred.setex(stash, sent.to_json)
    raise
  end

  def sent
    @sent ||= message.additional_attributes.to_h['telegram_sent'].to_h.merge(JSON.parse(Redis::Alfred.get(stash) || '{}'))
  end

  def stash
    "jeli:telegram:sent:#{message.id}"
  end
end
