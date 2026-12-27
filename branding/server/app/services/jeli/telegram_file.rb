# Файл клиента: Telegram -> хранилище. Всегда вне транзакции.
module Jeli::TelegramFile
  class Temporary < StandardError; end
  class Permanent < StandardError; end

  LIMIT = 20.megabytes
  WAIT = 'Файл пока не загрузился из Telegram. Пробуем ещё, он появится здесь сам.'.freeze
  GONE = 'Файл не загрузился из Telegram. Попросите прислать его ещё раз.'.freeze
  TOO_BIG = 'Файл не загрузился: он больше 20 МБ, такие Telegram не отдаёт. ' \
            'Попросите прислать файл поменьше или ссылку на него.'.freeze

  def self.fetch(channel, file, within:)
    raise Permanent, TOO_BIG if file[:file_size].to_i > LIMIT

    io = Timeout.timeout(within) { Down.download(url(channel, file[:file_id])) }
    # Сначала хранилище, потом сообщение: иначе сбой хранилища оставит вложение без файла.
    ActiveStorage::Blob.create_and_upload!(io: io, filename: file[:file_name].presence || io.original_filename || 'file',
                                           content_type: io.content_type)
  rescue Permanent
    raise
  rescue StandardError => e
    raise Temporary, e.class.name # в тексте ошибки бывает адрес с токеном
  end

  def self.url(channel, file_id)
    response = Jeli::TelegramSupport::Http.get("#{channel.telegram_api_url}/getFile", query: { file_id: file_id })
    path = response.parsed_response.dig('result', 'file_path') if response.success?
    return "https://api.telegram.org/file/bot#{channel.bot_token}/#{path}" if path.present?

    reason = response.parsed_response['description'].to_s
    raise Temporary if response.code != 400 || reason.include?('temporarily')

    raise Permanent, reason.include?('too big') ? TOO_BIG : GONE
  end
  private_class_method :url
end
