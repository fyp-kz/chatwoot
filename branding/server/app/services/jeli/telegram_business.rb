module Jeli::TelegramBusiness
  # Telegram шлёт накопленное сразу после setWebhook, а канал в базе появится чуть позже: такое событие повторяем.
  module Events
    class UnknownBot < StandardError; end

    private

    def log_inactive_channel(channel, params)
      raise UnknownBot unless channel

      super
    end
  end

  FILE_SECONDS = 5 # дольше текст не держим: файл догрузит Jeli::TelegramFileJob

  def perform
    transform_business_message!
    # Нажатие кнопки: сток ищет чат в самом callback_query, а Telegram кладёт его в message.
    params[:callback_query]&.then { |press| press[:chat] ||= press.dig(:message, :chat) }
    return unless private_message?

    data = params[:message]
    sender = data&.dig(:sender_business_bot, :id)
    return if sender && sender.to_s == inbox.channel.bot_token.partition(':').first

    if data && (sticker = data[:sticker])
      mime = sticker[:is_video] ? 'video/webm' : 'image/webp'
      data[:document] = sticker.merge(mime_type: sticker[:is_animated] ? 'application/x-tgsticker' : mime)
    end

    fetch_file if data && file && !stored
    Jeli::TelegramSupport.lock("chat:#{inbox.id}:#{telegram_params_chat_id}") { store }
    refresh_avatar if @contact && !params[:from_edit] # правка держит замок чата, аватар придёт со следующим сообщением
  end

  private

  def fetch_file
    @blob = Jeli::TelegramFile.fetch(inbox.channel, file, within: FILE_SECONDS)
  rescue Jeli::TelegramFile::Temporary
    @note = Jeli::TelegramFile::WAIT
  rescue Jeli::TelegramFile::Permanent => e
    @note = e.message
  end

  def store
    @message = stored
    if @message
      @blob&.purge_later
      return if @message.additional_attributes['telegram_done']

      # Прошлая попытка упала сразу после записи: владелец не узнал о сообщении.
      @message.send(:execute_after_create_commit_callbacks)
    else
      create_message
    end
    if @message.additional_attributes['telegram_note'] == Jeli::TelegramFile::WAIT
      Jeli::TelegramFileJob.set(wait: 10.seconds)
                           .perform_later(@message.id, file.slice(:file_id, :file_name, :file_size), file_content_type.to_s)
    end
    Jeli::TelegramSupport.mark(@message, telegram_done: true)
  end

  # Повтор узнаём только по update_id. message_id у разных людей совпадает.
  # Исключение: правка пришла раньше оригинала и уже сохранена, её текст новее.
  def stored
    row = Message.unscoped.where(inbox_id: inbox.id, source_id: telegram_params_message_id.to_s)
                 .where("additional_attributes ->> 'telegram_update_id' = ?", params[:update_id].to_s).take
    return row if row || params[:message].blank?

    row = Jeli::TelegramSupport.original(inbox, params[:message])
    marks = row&.additional_attributes.to_h
    row if marks['telegram_from_edit'] && marks['telegram_date'] == params[:message][:date].to_i
  end

  # Тот же порядок, что в стоке 4.17.1, без запроса аватара перед записью.
  def create_message
    set_contact
    set_conversation
    @message = @conversation.messages.build(
      account_id: inbox.account_id,
      inbox_id: inbox.id,
      message_type: message_type,
      sender: message_sender,
      content_attributes: telegram_params_content_attributes,
      source_id: telegram_params_message_id.to_s,
      additional_attributes: {
        telegram_update_id: params[:update_id], telegram_date: params.dig(:message, :date)&.to_i,
        telegram_connection: telegram_params_business_connection_id.to_s, telegram_from_edit: params[:from_edit],
        telegram_edit_date: params.dig(:message, :edit_date)&.to_i, telegram_note: @note
      }.compact
    )
    process_message_attachments if message_params?
    @message.content = [telegram_params_message_content.presence, @note].compact.join("\n\n").presence
    @message.content ||= describe(params[:message] || {}) if @message.attachments.empty?
    @message.save!
  end

  def attach_files
    @message.attachments.new(account_id: @message.account_id, file_type: file_content_type, file: @blob) if @blob
  end

  def describe(data)
    if (poll = data[:poll])
      "[Опрос] #{poll[:question]} #{Array(poll[:options]).pluck(:text).join(' / ')}".strip
    elsif (dice = data[:dice])
      "[#{dice[:emoji]}] Выпало: #{dice[:value]}"
    elsif data[:story]
      '[История] Посмотреть её можно только в Telegram.'
    else
      '[Такое сообщение Jeli пока не показывает] Попросите написать словами или прислать файлом.'
    end
  end

  def refresh_avatar
    update_contact_avatar
  rescue StandardError => e
    Rails.logger.warn("Telegram: аватар не получен: #{e.class}")
  end

  def set_conversation
    super
    data = params[:business_message]
    return unless data&.dig(:business_connection_id).present?

    # One owner per bot. Compare and merge atomically so a delayed message
    # still gets saved without reverting the reply address.
    attrs = { business_connection_id: data[:business_connection_id], telegram_message_date: data[:date].to_i }
    Conversation.where(id: @conversation.id)
                .where("COALESCE((additional_attributes ->> 'telegram_message_date')::bigint, 0) <= ?", data[:date].to_i)
                .update_all(['additional_attributes = additional_attributes || ?::jsonb', attrs.to_json])
  end
end
