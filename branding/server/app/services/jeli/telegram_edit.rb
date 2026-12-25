# Правка сообщения. Сток глотает любую ошибку и ищет оригинал только в последнем диалоге.
module Jeli::TelegramEdit
  def perform
    key = params[:edited_business_message].present? ? :business_message : :message
    data = params[:"edited_#{key}"]
    Jeli::TelegramSupport.lock("chat:#{inbox.id}:#{data.dig(:chat, :id)}") do
      row = Jeli::TelegramSupport.original(inbox, data)
      # Строка из этой же правки: прошлая попытка могла упасть до уведомления, доделает приём.
      next edit(row, data) if row && row.additional_attributes.to_h['telegram_update_id'] != params[:update_id]

      # Оригинала нет: ещё не пришёл или написан до подключения бота. Сохраняем правку как сообщение.
      created = { key => data, update_id: params[:update_id], from_edit: true }.with_indifferent_access
      Telegram::IncomingMessageService.new(inbox: inbox, params: created).perform
    end
  end

  private

  def edit(row, data)
    text = data[:text].presence || data[:caption].presence
    return unless text

    row.with_lock do
      attrs = row.additional_attributes.to_h
      next if attrs['telegram_edit_date'].to_i > data[:edit_date].to_i # повтор старой правки

      note = attrs['telegram_note']
      text = "#{text}\n\n#{note}" if note.present? && row.content.to_s.include?(note)
      row.update!(content: text, additional_attributes: attrs.merge('telegram_edit_date' => data[:edit_date].to_i))
    end
  end
end
