# Письмо тому, у кого вход в Jeli уже есть: кто и в какой кабинет его добавил. Новым людям пишет сток.
class Jeli::BusinessPresetTeamMailer < ApplicationMailer
  layout false

  def letter(member_id)
    member = params[:account].account_users.find_by(id: member_id)
    return if member.nil? || !smtp_config_set_or_development?

    @kazakh = Jeli::DailySummary.kazakh?(params[:account])
    @new = !member.user.confirmed?
    @inviter = Jeli::DailySummary.clean(member.inviter&.available_name)
    @more = member.user.account_users.many?
    @url = "#{ENV.fetch('FRONTEND_URL')}/#{path(member)}"
    name = Jeli::DailySummary.clean(params[:account].name)
    name = name ? "«#{name}»" : 'Jeli'
    @title = pick("Вас добавили в кабинет #{name}", "Сізді #{name} кабинетіне қосты")
    mail(to: member.user.email, subject: @title)
  end

  private

  # Без подтверждённой почты войти нельзя: новый пароль подтверждает её, как в стоковом приглашении.
  def path(member)
    return "jeli/cabinets/#{member.account_id}" unless @new

    "app/auth/password/edit?reset_password_token=#{member.user.send(:set_reset_password_token)}"
  end

  def pick(russian, kazakh)
    @kazakh ? kazakh : russian
  end
  helper_method :pick
end
