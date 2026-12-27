Rails.application.config.to_prepare do
  MessageTemplates::HookExecutionService.prepend(Jeli::BusinessPresetSilence)
  AgentBuilder.prepend(Jeli::BusinessPresetTeam)
  Api::V1::Accounts::AgentsController.prepend(Jeli::BusinessPresetTeam::Answers)
  DeviseOverrides::PasswordsController.prepend(Jeli::BusinessPresetTeam::Password)
  User.prepend(Jeli::BusinessPresetTeam::Letter)
  # Приглашение живёт месяц, пока человек не подтвердил почту или не сменил её
  AccountUser.generates_token_for(:jeli_invitation, expires_in: 30.days) { Digest::SHA256.hexdigest("#{user.email} #{user.confirmed_at}") }
  Labels::UpdateService.prepend(Jeli::BusinessPresetLabelRename)
end

# Кнопка письма о приглашении
Rails.application.routes.append do
  get '/jeli/cabinets/:id', constraints: { id: /\d+/ }, format: false, to: redirect(status: 302) { |params, request|
    "#{ENV.fetch('FRONTEND_URL')}/app/#{Jeli::BusinessPresetTeam.door(params[:id], request)}"
  }
end

# Ссылка для пароля одноразовая, но люди и дальше входят через письмо. Сработавшая ведёт на вход, а не на форму пароля;
# у кого вход уже выполнен, того форма входа сама пускает в кабинет.
Rails.application.routes.prepend do
  used = lambda do |request|
    token = request.query_parameters['reset_password_token'].to_s
    token.present? && !Jeli::BusinessPresetTeam.sets_password?(token)
  end
  get '/app/auth/password/edit', constraints: used, format: false, to: redirect("#{ENV.fetch('FRONTEND_URL')}/app/login", status: 302)
end
