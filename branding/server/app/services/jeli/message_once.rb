# Телефон не дождался ответа и повторил отправку: по client_echo_id отдаём уже созданное сообщение.
module Jeli::MessageOnce
  def perform
    echo_id = content_attributes.with_indifferent_access[:client_echo_id].to_s
    return super if echo_id.blank?

    Message.transaction do
      Message.connection.execute(Message.sanitize_sql(['SELECT pg_advisory_xact_lock(hashtext(?))', "#{@conversation.id}:#{echo_id}"]))
      @message = @conversation.messages.where('content_attributes::text LIKE ?', "%#{Message.sanitize_sql_like(echo_id)}%")
                              .detect { |row| row.content_attributes['client_echo_id'].to_s == echo_id } || super
    end
  end
end
