# В личный Telegram владельцу пишут и друзья: наши автоответы туда не уходят, написанные им самим уходят.
module Jeli::BusinessPresetSilence
  private

  def should_send_greeting?
    super && !preset_text_in_personal_chat?('greeting_message')
  end

  def should_send_out_of_office_message?
    super && !preset_text_in_personal_chat?('out_of_office_message')
  end

  def preset_text_in_personal_chat?(field)
    ours = conversation.account.internal_attributes.dig(Jeli::BusinessPreset::LEDGER, 'inboxes', inbox.id.to_s, field)
    return false if ours.blank? || plain(ours) != plain(inbox[field])

    # Из базы: Jeli::TelegramBusiness пишет подключение мимо загруженного объекта.
    Conversation.where(id: conversation.id).pick(Arel.sql("additional_attributes ->> 'business_connection_id'")).present?
  end

  # Редактор кабинета при сохранении сам меняет переносы и ставит «\».
  def plain(text)
    text.gsub(/[[:space:]\\]+/, '')
  end
end
