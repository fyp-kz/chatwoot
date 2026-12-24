# Первый вход: «чем занимаетесь» → подключение канала. Подмешан в OnboardingsController.
module Jeli::Onboarding
  BUSINESS_TYPES = %w[shop beauty delivery school other].freeze

  # Стартовое наполнение кабинета. Его сбой не должен останавливать человека.
  def self.fill(account, inbox: nil)
    key = account.custom_attributes['business_type']
    return unless key && defined?(Jeli::BusinessPreset)

    locale = account.custom_attributes.dig('signup_attribution', 'lang') || 'ru'
    Jeli::BusinessPreset.apply(account: account, key: key, inbox: inbox, locale: locale)
  rescue StandardError => e
    Rails.logger.error("Наполнение кабинета #{account.id}: #{e.class} #{e.message}")
  end

  def update
    if params[:onboarding_step] == 'account_details'
      return render_step_error(:name_blank) if params.key?(:name) && params[:name].blank?
      return render_step_error(:business_type_unknown) unless BUSINESS_TYPES.include?(params[:business_type])
    end
    super
  end

  private

  # Сток показывает inbox_setup только в облачной версии, нам он нужен всегда.
  def complete_account_details
    return unless current_step == 'account_details'

    @account.assign_attributes(account_params)
    attributes = @account.custom_attributes
    attributes.merge!(custom_attributes_params)
    attributes['business_type'] = params[:business_type]
    # +05 как в Казахстане: у Asia/Almaty в образе ещё +06.
    attributes['timezone'] = 'Asia/Tashkent' if attributes['timezone'].blank?
    move_to_step('inbox_setup')
    Jeli::Onboarding.fill(@account)
  end

  def render_step_error(code)
    render json: { message: I18n.t("jeli_start.#{code}", locale: :ru), error_code: code }, status: :unprocessable_entity
  end
end
