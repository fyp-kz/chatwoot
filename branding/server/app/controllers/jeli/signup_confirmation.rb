# Ссылка из письма: понятная причина отказа вместо «Invalid token».
module Jeli::SignupConfirmation
  def create
    # Пустой токен нашёл бы в базе человека, у которого его нет.
    return super if params[:confirmation_token].is_a?(String) && params[:confirmation_token].present?

    render_confirmation_error
  end

  private

  def render_confirmation_error
    code = @confirmable&.confirmed_at ? 'confirm_already' : 'confirm_invalid'
    render json: { message: I18n.t("jeli.signup.#{code}", locale: :ru), error_code: code, redirect_url: '/' }, status: :unprocessable_entity
  end
end
