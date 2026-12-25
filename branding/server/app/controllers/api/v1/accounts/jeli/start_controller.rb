class Api::V1::Accounts::Jeli::StartController < Api::V1::Accounts::BaseController
  before_action :check_admin_authorization?, only: :whatsapp_request

  def widget_status
    render json: ::Jeli::WidgetStatus.for(Current.account.web_widgets.joins(:inbox).find_by!(inboxes: { id: params[:inbox_id] }).inbox.id)
  end

  def whatsapp_request
    phone = normalized_phone
    unless phone
      return render json: { message: I18n.t('jeli_start.phone_invalid', locale: :ru), error_code: 'phone_invalid' },
                    status: :unprocessable_entity
    end

    request = { 'phone' => phone, 'at' => Time.current.iso8601 }
    previous = nil
    Current.account.with_lock do
      previous = Current.account.custom_attributes['whatsapp_request']
      Current.account.custom_attributes['whatsapp_request'] = request
      Current.account.save!
    end
    notify_team(phone) unless previous&.dig('phone') == phone
    render json: request, status: :created
  end

  private

  # Чужой кабинет не отличается от несуществующего.
  def account_accessible_for_user?(account)
    raise ActiveRecord::RecordNotFound unless account.account_users.exists?(user_id: current_user.id)

    super
  end

  def normalized_phone
    text = params[:phone].to_s.strip
    return unless text.match?(/\A\+?[\d[:space:]()\-.]{10,30}\z/)

    digits = text.gsub(/\D/, '')
    digits = "7#{digits}" if digits.length == 10 && !text.start_with?('+')
    "+7#{digits[1..]}" if digits.match?(/\A[78][3-9]\d{9}\z/)
  end

  def notify_team(phone)
    team = ENV['JELI_TEAM_EMAIL'].presence
    ::Jeli::WhatsappRequestMailer.with(account: Current.account).notify(team, phone).deliver_later if team
  end
end
