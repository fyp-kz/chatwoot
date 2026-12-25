# Первый вход: «чем занимаетесь» → подключение канала. Подмешан в OnboardingsController.
module Jeli::Onboarding
  BUSINESS_TYPES = %w[shop beauty delivery school other].freeze

  # Стартовое наполнение кабинета. Его сбой не должен останавливать человека.
  def self.fill(account, inbox: nil)
    key = account.custom_attributes['business_type']
    show_to_everyone(account, inbox) if inbox && !key
    return unless key && defined?(Jeli::BusinessPreset)

    locale = account.custom_attributes.dig('signup_attribution', 'lang') || 'ru'
    Jeli::BusinessPreset.apply(account: account, key: key, inbox: inbox, locale: locale)
  rescue StandardError => e
    Rails.logger.error("Наполнение кабинета #{account.id}: #{e.class} #{e.message}")
  end

  # Канал подключён: первый вход закончен, даже если человек закрыл страницу, не нажав «Перейти в кабинет».
  # Иначе ссылки из писем снова ведут его на выбор канала. Экран успеха от этого шага не зависит.
  def self.finish(account)
    account.with_lock do
      account.update!(custom_attributes: account.custom_attributes.except('onboarding_step')) if account.custom_attributes['onboarding_step'] == 'inbox_setup'
    end
  rescue StandardError => e
    Rails.logger.error("Первый вход кабинета #{account.id}: #{e.class} #{e.message}")
  end

  # Кабинеты старше первого входа: простой экран подключения не спрашивает сотрудников, без этого канал не увидел бы никто.
  # Старый список каналов спрашивает сам и заменяет этот состав выбранным.
  def self.show_to_everyone(account, inbox)
    return unless Current.user && %w[Channel::Telegram Channel::WebWidget].include?(inbox.channel_type)

    inbox.add_members(account.user_ids - inbox.member_ids)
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
    @account.inboxes.exists? ? finish_onboarding : move_to_step('inbox_setup')
    hide_email_name
    Jeli::Onboarding.fill(@account)
  end

  # Имя при регистрации сделано из почты: aika.1985@… это «Aika 1985». Клиентам вместо него видно название бизнеса.
  def hide_email_name
    owner = Current.user
    return if params[:name].blank? || owner.display_name.present? || Current.account_user&.inviter_id
    return unless @account.custom_attributes['signup_attribution']

    plain = ->(text) { text.to_s.downcase.sub(/\+.*/, '').gsub(/[\s._-]+/, '') }
    owner.update(display_name: @account.name) if plain.call(owner.name) == plain.call(owner.email.split('@').first)
  end

  def render_step_error(code)
    render json: { message: I18n.t("jeli_start.#{code}", locale: :ru), error_code: code }, status: :unprocessable_entity
  end
end
