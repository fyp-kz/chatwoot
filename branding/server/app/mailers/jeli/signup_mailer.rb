# Письма входа. Тексты в views/devise/mailer только русские, поэтому и темы всегда русские.
module Jeli::SignupMailer
  def self.prepended(base)
    base.layout 'devise/mailer/layouts/letter' # без «layouts» в пути Rails искал бы в views/layouts
  end

  def confirmation_instructions(record, token, opts = {})
    member = record.account_users.first
    @inviter_name = member&.inviter&.name
    @account_name = member&.account&.name.presence || 'Jeli'
    @kind = if record.unconfirmed_email.present? then :email_change
            elsif record.confirmed? then :ready
            elsif @inviter_name then :invite
            else :signup
            end
    subject = I18n.t("jeli.confirmation_subject.#{@kind}", locale: :ru, inviter: @inviter_name, account: @account_name).squish
    super(record, token, { subject: subject }.merge(opts))
  end

  private

  def switch_locale(&)
    I18n.with_locale(:ru, &)
  end
end
