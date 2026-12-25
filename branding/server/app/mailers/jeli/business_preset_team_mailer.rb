# Письмо приглашённому: кто и в какой кабинет его добавил.
class Jeli::BusinessPresetTeamMailer < ApplicationMailer
  # Письмо шлют незнакомым людям, поэтому имя с контактом (почта, @ник, ссылка, длинное число) не показываем совсем,
  # а у «Dana.kz» убираем зону. Реклама без контакта пройдёт: её от названия не отличить.
  CONTACT = %r{[@\\<>]|www\W|(?<!\p{Nd})/|/(?!\p{Nd})|\p{Nd}(?:[[:space:]]*\p{Nd}){5,}}i
  ZONE = /[[:alnum:]]{3}\K(?:[[:space:]]?[\[(]?[.。][\])]?(?:[a-z]{2,}|рф|қаз)(?![[:alpha:]]))+/i

  layout false

  def self.invite(member)
    ActiveRecord.after_all_transactions_commit { with(account: member.account).letter(member.id).deliver_later }
  end

  def letter(member_id)
    member = params[:account].account_users.find_by(id: member_id)
    return if member.nil? || !smtp_config_set_or_development?

    @kazakh = Jeli::DailySummary.kazakh?(params[:account])
    @new = !member.user.confirmed?
    @inviter = shown(member.inviter&.available_name)
    @more = member.user.account_users.many?
    @url = "#{ENV.fetch('FRONTEND_URL')}/#{path(member)}"
    name = shown(params[:account].name)
    name = name ? "«#{name}»" : 'Jeli'
    @title = pick("Вас добавили в кабинет #{name}", "Сізді #{name} кабинетіне қосты")
    mail(to: member.user.email, subject: @title)
  end

  private

  # Без подтверждённой почты войти нельзя: новый пароль подтверждает её, как в стоковом приглашении.
  # Ключ в базе не хранится, поэтому следующее приглашение не гасит кнопку этого письма.
  def path(member)
    token = { invitation_token: member.generate_token_for(:jeli_invitation) } if @new
    ["jeli/cabinets/#{member.account_id}", token&.to_query].compact.join('?')
  end

  def shown(name)
    text = name.to_s.unicode_normalize(:nfkc).gsub(/\p{Cf}/, '')
    Jeli::DailySummary.clean(text.gsub(ZONE, '')) unless text.match?(CONTACT)
  end

  def pick(russian, kazakh)
    @kazakh ? kazakh : russian
  end
  helper_method :pick
end
