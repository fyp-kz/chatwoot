# Подтверждённая почта ещё не значит, что пароль придумал её хозяин. Доказано одно из двух: ссылку из письма открыли в том же
# браузере, где регистрировались, или пароль задан по письму. Без этого в чужой кабинет человека не добавляем.
module Jeli::MailboxProof
  KEY = 'jeli_mailbox'.freeze
  COOKIE = :jeli_signup
  # До этого дня регистрация была закрыта, входы заводил владелец сервера.
  SIGNUP_OPENED = Time.utc(2026, 12, 25)

  class Missing < ActiveRecord::RecordInvalid; end

  class << self
    # Записана сама почта: сменил её, доказывай заново
    def proven?(user)
      user.custom_attributes.to_h[KEY] == user.email || (user.confirmed? && user.confirmed_at < SIGNUP_OPENED)
    end

    def prove(user)
      user.update_columns(custom_attributes: user.custom_attributes.to_h.merge(KEY => user.email))
    end

    # Хозяин почты задаёт пароль: всё, что успел завести прежний вход, перестаёт работать. Остальное меняет сама смена пароля.
    def forget_login(user)
      user.assign_attributes(tokens: {}, unconfirmed_email: nil)
      user.access_token&.regenerate_token
      user.notification_subscriptions.destroy_all
    end
  end

  module Signup
    def create
      super
      # Без Sec-Fetch-Site не ставим: форму могла отправить чужая страница
      return if @user.nil? || @user.confirmed? || request.headers['Sec-Fetch-Site'] != 'same-origin'

      cookies.signed[COOKIE] = { value: @user.id, expires: 30.days, httponly: true, same_site: :lax,
                                 secure: ENV.fetch('FRONTEND_URL', '').start_with?('https') }
    end
  end

  module Confirmation
    private

    def render_confirmation_success
      Jeli::MailboxProof.prove(@confirmable) if cookies.signed[COOKIE] == @confirmable.id
      super
    end
  end
end
