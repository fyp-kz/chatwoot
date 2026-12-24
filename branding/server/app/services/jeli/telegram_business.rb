module Jeli::TelegramBusiness
  # A customer chat and even its message IDs can be identical for two owners.
  # Only a BusinessConnection update can link a new connection to an old one.
  def self.connection_ids(inbox, id)
    return [] unless id

    owners = inbox.account.internal_attributes.fetch("telegram_business_#{inbox.id}", {})
    owners.values.find { |ids| ids.include?(id) } || [id]
  end

  module Events
    private

    def process_event_params(channel, params)
      connection = params.dig(:telegram, :business_connection)
      return super unless connection

      account = channel.account
      account.with_lock do
        owners = account.internal_attributes["telegram_business_#{channel.inbox.id}"] ||= {}
        ids = owners[connection.fetch(:user).fetch(:id).to_s] ||= []
        id = connection.fetch(:id)
        next if ids.include?(id)

        # A disconnect can be the first event seen for a pre-overlay conversation.
        connection[:is_enabled] ? ids.push(id) : ids.unshift(id)
        account.save!
      end
    end
  end

  module Channel
    def business_connection_id(message)
      Jeli::TelegramBusiness.connection_ids(message.inbox, super).last
    end
  end

  module Routing
    private

    def telegram_conversations(id)
      scope = @contact_inbox.conversations
      return scope.where("conversations.additional_attributes ->> 'business_connection_id' IS NULL") unless id

      scope.where("conversations.additional_attributes ->> 'business_connection_id' IN (?)", Jeli::TelegramBusiness.connection_ids(inbox, id))
    end
  end

  module Incoming
    include Routing

    def perform
      data = params[:business_message]
      return super unless data
      return if data.dig(:sender_business_bot, :id).to_s == inbox.channel.bot_token.partition(':').first

      # Keep the actual sticker even if Telegram omits its optional thumbnail.
      if (sticker = data[:sticker])
        mime = sticker[:is_video] ? 'video/webm' : 'image/webp'
        data[:document] = sticker.merge(mime_type: sticker[:is_animated] ? 'application/x-tgsticker' : mime)
      end
      Message.transaction { super }
    end

    private

    def set_conversation
      id = telegram_params_business_connection_id
      scope = telegram_conversations(id)
      if params[:business_message]
        @contact_inbox.lock!
        raise ActiveRecord::Rollback if Message.where(conversation_id: scope, source_id: telegram_params_message_id.to_s).exists?
      end

      scope = scope.where.not(status: :resolved) unless inbox.lock_to_single_conversation
      @conversation = scope.last || Conversation.create!(conversation_params)
    end
  end

  module Edits
    include Routing

    private

    def find_conversation
      data = params[:edited_message]
      scope = telegram_conversations(data[:business_connection_id])
      scope = scope.joins(:messages).where(messages: { source_id: data.fetch(:message_id).to_s }) if data[:business_connection_id]
      @conversation = scope.last
    end
  end
end
