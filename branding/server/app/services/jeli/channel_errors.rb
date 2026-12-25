# Ошибки подключения Telegram с кодом и русским текстом. Подмешан в InboxesController.
module Jeli::ChannelErrors
  # Двойное нажатие: оба запроса прошли проверку, второй остановила база.
  def create
    super
  rescue ActiveRecord::RecordNotUnique
    raise unless params.dig(:channel, :type) == 'telegram'

    render_token_taken(Channel::Telegram.new(bot_token: params.dig(:channel, :bot_token)).bot_token)
  end

  private

  def render_record_invalid(exception)
    return super unless exception.record.is_a?(Channel::Telegram)

    error = exception.record.errors.first
    return render_token_taken(exception.record.bot_token) if error.type == :taken

    render json: { message: error.message, error_code: error.type }, status: :unprocessable_entity
  end

  def render_token_taken(token)
    # Current к этому моменту уже очищен
    text = @current_account.telegram_channels.exists?(bot_token: token) ? 'token_taken_here' : 'token_taken'
    render json: { message: I18n.t("jeli_start.#{text}", locale: :ru), error_code: 'token_taken' }, status: :unprocessable_entity
  end
end
