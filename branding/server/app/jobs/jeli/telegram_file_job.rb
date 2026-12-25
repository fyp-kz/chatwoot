# Догружает файл, который не скачался сразу: примерно час с растущими паузами.
class Jeli::TelegramFileJob < ApplicationJob
  WAITS = [30, 60, 120, 300, 600, 900, 1500].freeze

  queue_as :low
  sidekiq_options retry: 15
  retry_on Jeli::TelegramFile::Temporary, attempts: WAITS.size + 1, wait: ->(count) { WAITS[count - 1] } do |job, _error|
    job.settle(Jeli::TelegramFile::GONE)
  end

  def perform(message_id, file, type)
    message = Message.find_by(id: message_id)
    return unless waiting?(message)

    blob = Jeli::TelegramFile.fetch(message.inbox.channel, file, within: 120)
    attached = settle(nil) { |row| row.attachments.new(account_id: row.account_id, file_type: type, file: blob) }
    blob.purge_later unless attached
  rescue Jeli::TelegramFile::Permanent => e
    settle(e.message)
  end

  # Меняем только свою пометку: правки клиента и сотрудника остаются.
  def settle(note)
    message = Message.find_by(id: arguments.first) || return
    message.with_lock do
      next unless waiting?(message)

      yield message if block_given?
      old = message.additional_attributes['telegram_note']
      message.content = message.content.to_s.sub(/\s*#{Regexp.escape(old)}/) { note ? "\n\n#{note}" : '' }.strip.presence
      message.additional_attributes = message.additional_attributes.merge('telegram_note' => note)
      message.save!
    end
  end

  private

  def waiting?(message)
    message && !message.deleted && message.additional_attributes.to_h['telegram_note'] == Jeli::TelegramFile::WAIT
  end
end
