module Jeli::TelegramBusiness
  def perform
    data = params[:business_message]
    return super unless data

    sender = data.dig(:sender_business_bot, :id)
    return if sender && sender.to_s == inbox.channel.bot_token.partition(':').first

    if (sticker = data[:sticker])
      mime = sticker[:is_video] ? 'video/webm' : 'image/webp'
      data[:document] = sticker.merge(mime_type: sticker[:is_animated] ? 'application/x-tgsticker' : mime)
    end
    super
  end

  private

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
