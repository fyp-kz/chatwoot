# Новый пароль по ссылке из письма: сброс и приглашение сотрудника.
# Ссылка одноразовая: второй раз говорим по-русски, что делать.
module Jeli::SignupPassword
  def update
    digest = Devise.token_generator.digest(self, :reset_password_token, params[:reset_password_token].to_s)
    return super if digest.present? && User.exists?(reset_password_token: digest)

    render json: { message: I18n.t('jeli_cabinet.link_used', locale: :ru), error_code: 'link_used', redirect_url: '/' }, status: :unprocessable_entity
  end

  private

  def render_record_invalid(exception)
    return super unless exception.record.errors.include?(:password)

    log_handled_error(exception)
    render json: { message: I18n.t('jeli.signup.weak_password', locale: :ru), error_code: 'weak_password' }, status: :unprocessable_entity
  end
end
