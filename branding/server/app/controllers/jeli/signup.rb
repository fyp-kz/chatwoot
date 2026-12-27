# Саморегистрация: русский кабинет, метки рекламы, понятные ошибки с error_code.
# «Добавить кабинет» из уже открытого кабинета идёт стоковым путём.
module Jeli::Signup
  UTM_KEYS = %w[utm_source utm_medium utm_campaign utm_content utm_term].freeze
  FREE_MAIL = %w[gmail googlemail mail bk inbox list internet yandex ya rambler icloud me outlook hotmail live yahoo proton protonmail].freeze

  def create
    super
  rescue ActiveRecord::RecordNotUnique
    render_signup_error('email_taken', :forbidden) # два нажатия подряд
  end

  private

  def self_signup?
    action_name == 'create' && current_user.nil?
  end

  def switch_locale(&)
    self_signup? ? I18n.with_locale(:ru, &) : super
  end

  def account_params
    return super unless self_signup?

    super.tap do |permitted|
      email = permitted[:email].to_s.strip.downcase
      local, domain = email.split('@', 2)
      permitted[:email] = email
      permitted[:user_full_name] = local if permitted[:user_full_name].blank?
      # Экран регистрации выводит имя из почты, и человек с gmail.com получал кабинет «Gmail».
      # Romashka с почтой на romashka.kz остаётся: в приложении название пишет сам человек.
      provider = domain.to_s.split('.').first
      name = permitted[:account_name].to_s.strip
      invented = FREE_MAIL.include?(provider) && name.casecmp?(provider)
      permitted[:account_name] = I18n.t('jeli.signup.account_name') if name.blank? || invented
    end
  end

  # Сток переименовывает кабинет по домену почты. Вместо этого запоминаем, откуда человек пришёл.
  def enqueue_branding_enrichment
    return super unless self_signup?

    @account.custom_attributes['signup_attribution'] = signup_attribution
    @account.save!
  end

  def signup_attribution
    raw = params[:signup_attribution]
    raw = {} unless raw.is_a?(ActionController::Parameters)
    utm = UTM_KEYS.index_with { |key| raw[key].is_a?(String) ? raw[key].scrub('').delete("\0").strip.first(200) : nil }
    utm.compact_blank.merge('lang' => (raw[:lang].presence || params[:locale]) == 'kk' ? 'kk' : 'ru')
  end

  def check_signup_enabled
    super
  rescue ActionController::RoutingError
    render_signup_error('signup_disabled', :not_found)
  end

  def validate_captcha
    super
  rescue StandardError => e # не прошёл проверку или hCaptcha не ответила
    log_handled_error(e)
    render_signup_error('captcha', :unprocessable_entity)
  end

  def render_error_response(exception)
    code = case exception
           when CustomExceptions::Account::UserExists then 'email_taken'
           when CustomExceptions::Account::InvalidEmail
             exception.message == I18n.t('errors.signup.invalid_email') ? 'email_invalid' : 'email_disposable'
           end
    return super unless self_signup? && code

    log_handled_error(exception)
    render_signup_error(code, exception.http_status)
  end

  def render_record_invalid(exception)
    errors = exception.record.errors
    code = if errors.of_kind?(:email, :taken) then 'email_taken'
           elsif errors.include?(:email) then 'email_invalid'
           elsif errors.include?(:password) then 'weak_password'
           end
    return super unless self_signup? && code

    log_handled_error(exception)
    render_signup_error(code, :unprocessable_entity)
  end

  def render_signup_error(code, status)
    render json: { message: I18n.t("jeli.signup.#{code}", locale: :ru), error_code: code }, status: status
  end
end
