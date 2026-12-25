module Jeli::BusinessPresetTeam
  # Писем-приглашений в день: от одного человека во всех его кабинетах и одному адресу от всех.
  LETTERS_FROM = 30
  LETTERS_TO = 5

  # Сток собирает текст отказа, уже вернувшись к английскому. Отвечаем на языке владельца.
  module Answers
    private

    def render_record_invalid(error)
      switch_locale_using_account_locale { super }
    end

    def render_error_response(error)
      switch_locale_using_account_locale { super }
    end
  end

  private

  def create_account_user
    super.tap do |member|
      send_invitation_letter(member) unless @new_user
      # Стоковый приглашённый не состоит ни в одном канале и видит пустой кабинет.
      # В кабинетах с нашим набором он сразу во всех каналах. Один раз: убранного владельцем никто не возвращает.
      next unless account.internal_attributes.key?(Jeli::BusinessPreset::LEDGER)

      account.inboxes.each { |inbox| inbox.add_members([@user.id] - inbox.member_ids) }
    end
  end

  # Сток пишет только новым людям. У кого вход уже есть, тот о приглашении не узнавал.
  def send_invitation_letter(member)
    reserve_invitation_email_capacity
    # Ещё ни разу не входил: после выбора пароля сток откроет последний активный кабинет, пусть это будет этот.
    member.update_columns(active_at: Time.current) unless @user.confirmed?
    ActiveRecord.after_all_transactions_commit do
      Jeli::BusinessPresetTeamMailer.with(account: account).letter(member.id).deliver_later
    end
  end

  # Стоковый предел работает только в облаке Chatwoot, у нас он всегда пропускает.
  def reserve_invitation_email_capacity
    super
    counts = { "from:#{inviter.id}" => LETTERS_FROM, "to:#{@user.email}" => LETTERS_TO }
    return if counts.all? { |key, limit| Rack::Attack.cache.count("jeli:invite:#{key}", 1.day).to_i <= limit }

    raise CustomExceptions::Account::EmailLimitExceeded.new({})
  end
end
