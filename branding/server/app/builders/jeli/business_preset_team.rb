module Jeli::BusinessPresetTeam
  # Писем-приглашений в день: от одного человека во всех его кабинетах и одному адресу от всех.
  LETTERS_FROM = 30
  LETTERS_TO = 5
  COOKIE = 'cw_d_session_info'.freeze

  class << self
    def within?(key, limit)
      Rack::Attack.cache.count("jeli:invite:#{key}", 1.day).to_i <= limit
    end

    # Ссылка ещё может задать пароль: приглашение человека без подтверждённой почты или обычный сброс пароля.
    def sets_password?(token)
      token.present? && (AccountUser.find_by_token_for(:jeli_invitation, token) || User.with_reset_password_token(token)).present?
    end

    # Куда ведёт кнопка письма. Форма входа сама не помнит, куда человек шёл, и открывает его прошлый кабинет;
    # нужный она узнаёт только из sso_account_id.
    def door(id, request)
      token = request.query_parameters['invitation_token'].to_s
      return "auth/password/edit?#{{ reset_password_token: token }.to_query}" if sets_password?(token)
      return "accounts/#{id}/dashboard" if signed_in?(request.cookies[COOKIE], id)

      # С мёртвой или чужой кукой форма входа не показалась бы, а sso_account_id потерялся
      request.cookie_jar.delete(COOKIE)
      "login?sso_account_id=#{id}"
    end

    private

    # Вход живой и принадлежит человеку из этого кабинета, а не хозяину чужого браузера
    def signed_in?(cookie, account_id)
      session = JSON.parse(cookie.to_s)
      return false unless session.is_a?(Hash)

      # Плюс в почте браузер не кодирует, и Rack читает его пробелом
      user = User.find_by(uid: session['uid'].to_s.tr(' ', '+'))
      user.present? && user.valid_token?(session['access-token'].to_s, session['client'].to_s) && user.account_users.exists?(account_id: account_id)
    rescue JSON::ParserError, ArgumentError
      false
    end
  end

  # Сток зовёт нового человека письмом с неочищенными именами, и то же письмо уходит по «отправить ещё раз».
  # Приглашённому и повтор пишем свой, не больше LETTERS_TO в день. Само приглашение владельца в этот счёт не входит.
  module Letter
    def send_confirmation_instructions(*)
      member = account_users.first unless confirmed? || unconfirmed_email.present?
      return super unless member&.inviter

      Jeli::BusinessPresetTeamMailer.invite(member) if Jeli::BusinessPresetTeam.within?("again:#{email}", LETTERS_TO)
    end
  end

  # Пароль задают по письму: годится любое из писем, и откроется кабинет именно из него.
  # before_action, а не update: область регистрации проверяет ссылку раньше стока.
  module Password
    def self.prepended(base)
      base.before_action :accept_jeli_invitation, only: :update
    end

    private

    def accept_jeli_invitation
      token = params[:reset_password_token].to_s
      member = AccountUser.find_by_token_for(:jeli_invitation, token)
      return unless member

      member.user.update_columns(reset_password_token: Devise.token_generator.digest(User, :reset_password_token, token))
      member.update_columns(active_at: Time.current)
    end

    # Сток подтверждает почту раньше, чем проверяет пароль. Слабый пароль отменяет и подтверждение, иначе заработал бы
    # старый пароль того, кто записал эту почту на себя до приглашения.
    def reset_password_and_confirmation(person)
      # Пустой пароль Devise не меняет, но сток после этого сохраняет человека как ни в чём не бывало
      if params[:password].blank?
        person.errors.add(:password, :blank)
        raise ActiveRecord::RecordInvalid, person
      end

      User.transaction do
        Jeli::MailboxProof.forget_login(person) unless Jeli::MailboxProof.proven?(person)
        super
        Jeli::MailboxProof.prove(person)
      end
    end
  end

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

  # Человеку уходит письмо «новый пароль», после него приглашение проходит. Письмо здесь: отказ откатил бы ссылку из него.
  def perform
    super
  rescue Jeli::MailboxProof::Missing
    @user.reload.send_reset_password_instructions if Jeli::BusinessPresetTeam.within?("proof:#{@user.email}", LETTERS_TO)
    raise
  end

  private

  def create_account_user
    ask_for_proof if !@new_user && @user.confirmed?
    forget_unproven_login unless @new_user || @user.confirmed?
    super.tap do |member|
      send_invitation_letter(member)
      # Стоковый приглашённый не состоит ни в одном канале и видит пустой кабинет.
      # В кабинетах с нашим набором он сразу во всех каналах. Один раз: убранного владельцем никто не возвращает.
      next unless account.internal_attributes.key?(Jeli::BusinessPreset::LEDGER)

      account.inboxes.each { |inbox| inbox.add_members([@user.id] - inbox.member_ids) }
    end
  end

  def ask_for_proof
    return if Jeli::MailboxProof.proven?(@user) || account.account_users.exists?(user: @user)

    @user.errors.add(:base, I18n.t('jeli.team.unproven', default: 'We emailed this person. Ask them to set a new password, then invite them again'))
    raise Jeli::MailboxProof::Missing, @user
  end

  # Почту мог записать на себя посторонний. Подтвердит её хозяин, и пароль, вход и ключ постороннего открыли бы ему чаты магазина.
  # Честный владелец, которого позвали до подтверждения, войдёт по ссылке из письма, а новый пароль задаст через «Забыли пароль».
  def forget_unproven_login
    @user.update_columns(encrypted_password: User.new(password: SecureRandom.hex(32)).encrypted_password, tokens: {},
                         pubsub_token: User.generate_unique_secure_token)
    @user.access_token&.regenerate_token
  end

  # С пробелом по краям человек с готовым входом не находился, и владелец видел английский отказ
  def email = super.to_s.strip

  # Сток пишет только новым людям, и посторонний мог исчерпать эти письма повторами. Мы пишем каждому сами.
  def user_needs_confirmation? = false

  def send_invitation_letter(member)
    reserve_invitation_email_capacity
    Jeli::BusinessPresetTeamMailer.invite(member)
  end

  # Стоковый предел работает только в облаке Chatwoot, у нас он всегда пропускает.
  def reserve_invitation_email_capacity
    super
    counts = { "from:#{inviter.id}" => LETTERS_FROM, "to:#{@user.email}" => LETTERS_TO }
    return if counts.all? { |key, limit| Jeli::BusinessPresetTeam.within?(key, limit) }

    raise CustomExceptions::Account::EmailLimitExceeded.new({})
  end
end
