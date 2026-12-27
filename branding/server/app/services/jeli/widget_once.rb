# Чат на сайте при плохой связи. Проверка: check_widget/run.sh.
# Кнопка «повторить» шлёт новый запрос без номера, браузер сам повторяет запрос после обрыва: без этого в базе два сообщения.
# Первые сообщения, пришедшие одновременно, без замка попадают в разные диалоги, и ответ на один из них посетитель не видит.
module Jeli::WidgetOnce
  WINDOW = 15.minutes
  IDLE = 6 # виджет сообщает «перестал печатать» через 4 секунды или когда палец ушёл с поля

  # Тот же текст, набранный заново, это новое сообщение: перед ним виджет присылает «печатает». Кнопка «повторить» не присылает.
  #   typing печатает · typed допечатал, ещё не послал · sent послал и, может быть, печатает дальше · idle послал и не печатает
  # ponytail: догадка. Начал новый текст и вернулся к старой кнопке: будет дубль, не потеря.
  # Точный путь ниже по echo_id, его должен прислать виджет.
  class << self
    def typing(id, status)
      state, ago = read(id)
      if status == 'on'
        # Отпускание Enter сразу после отправки тоже «печатает».
        write(id, 'typing') unless %w[sent idle].include?(state) && ago < 0.5
      elsif (closed = { 'typing' => 'typed', 'sent' => 'idle' }[state])
        write(id, closed, ago)
      end
    end

    def sent(id)
      state, ago = read(id)
      still_typing = (state == 'typing' && ago < 10) || (state == 'sent' && ago < IDLE)
      write(id, still_typing ? 'sent' : 'idle')
    end

    def retry?(id)
      state, ago = read(id)
      state == 'idle' || (state == 'sent' && ago > IDLE)
    end

    def lock(id)
      ::Message.connection.execute("SELECT pg_advisory_xact_lock(hashtext('jeli:widget:#{id.to_i}'))")
    end

    private

    def read(id)
      state, at = Redis::Alfred.get("jeli:widget:#{id}").to_s.split
      [state, Time.now.to_f - at.to_f]
    end

    def write(id, state, ago = 0)
      Redis::Alfred.setex("jeli:widget:#{id}", "#{state} #{Time.now.to_f - ago}", WINDOW.to_i)
    end
  end

  module Marks
    private

    def message_params
      super.merge(additional_attributes: { widget_sent_at: sent_at, widget_echo_id: echo_id }.compact_blank)
    end

    def sent_at
      params.dig(:message, :timestamp).to_s.first(100)
    end

    def echo_id
      params.dig(:message, :echo_id).to_s.first(100)
    end
  end

  module Messages
    include Marks

    # После обрыва виджет просит только сообщения новее последнего известного, а им бывает его собственное:
    # ответ, пришедший чуть раньше, терялся до перезагрузки. Лишние виджет отбрасывает сам.
    def index
      super
      return if params[:after].blank? || conversation.nil?

      @messages = (MessageFinder.new(conversation, filter_internal_messages: true).perform.to_a | @messages.to_a).sort_by(&:id)
    end

    def create
      repeat = nil
      ::Message.transaction do
        Jeli::WidgetOnce.lock(@contact_inbox.id)
        repeat = sent_before
        repeat ? @message = repeat : super
      end
      Jeli::WidgetOnce.sent(@contact_inbox.id) unless repeat
    end

    private

    def set_conversation
      return if conversation.present?

      ::Conversation.transaction do
        Jeli::WidgetOnce.lock(@contact_inbox.id)
        super
      end
    end

    def sent_before
      mine = conversation.messages.incoming.reorder(id: :desc)
      return mine.find_by("additional_attributes ->> 'widget_echo_id' = ?", echo_id) if echo_id.present?

      files = checksums
      mine.where(content: params.dig(:message, :content), created_at: WINDOW.ago..).detect do |old|
        old.attachments.map { |item| item.file.blob&.checksum }.sort == files &&
          old.content_attributes['in_reply_to'].to_i == params.dig(:message, :reply_to).to_i && resend?(old, files)
      end
    end

    def resend?(old, files)
      # Браузер повторил запрос сам: время в нём то же до секунды. Набрать и послать одно и то же дважды за секунду человек не успеет.
      return true if sent_at.present? && old.additional_attributes['widget_sent_at'] == sent_at
      # Владелец уже ответил: то же «да» может быть ответом на новый вопрос. Сомневаемся, значит сохраняем.
      return false if conversation.messages.outgoing.exists?(private: false, id: old.id..)

      files.any? || Jeli::WidgetOnce.retry?(@contact_inbox.id)
    end

    def checksums
      Array(params.dig(:message, :attachments)).map do |file|
        next ActiveStorage::Blob.find_signed(file)&.checksum.to_s if file.is_a?(String)

        Digest::MD5.file(file.path).base64digest
      end.sort
    end
  end

  module Conversations
    include Marks

    # Форма перед чатом: ответ потерян, форма осталась на экране, второе нажатие создавало второй диалог.
    def create
      ::Conversation.transaction do
        Jeli::WidgetOnce.lock(@contact_inbox.id)
        last = conversations.last
        next super unless last && !last.resolved? && last.created_at > WINDOW.ago &&
                          last.messages.incoming.exists?(content: params.dig(:message, :content))

        process_update_contact # имя или телефон могли поправить
        @conversation = last.reload
      end
    end

    private

    # Стоит перед toggle_typing: до первого сообщения диалога ещё нет, а «печатает» уже важно.
    def render_not_found_if_empty
      Jeli::WidgetOnce.typing(@contact_inbox.id, params[:typing_status]) if action_name == 'toggle_typing'
      super
    end
  end
end
