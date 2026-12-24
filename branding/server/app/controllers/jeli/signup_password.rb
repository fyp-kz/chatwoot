# Ссылка «задать пароль» из приглашения одноразовая: второй раз говорим по-русски, что делать.
module Jeli::SignupPassword
  def update
    digest = Devise.token_generator.digest(self, :reset_password_token, params[:reset_password_token].to_s)
    return super if digest.present? && User.exists?(reset_password_token: digest)

    render json: { message: I18n.t('jeli.signup.confirm_invalid', locale: :ru), redirect_url: '/' }, status: :unprocessable_entity
  end
end
