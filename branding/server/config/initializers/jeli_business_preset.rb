Rails.application.config.to_prepare do
  MessageTemplates::HookExecutionService.prepend(Jeli::BusinessPresetSilence)
  AgentBuilder.prepend(Jeli::BusinessPresetTeam)
  Api::V1::Accounts::AgentsController.prepend(Jeli::BusinessPresetTeam::Answers)
  Labels::UpdateService.prepend(Jeli::BusinessPresetLabelRename)
end

# Кнопка письма о приглашении. Форма входа сама не помнит, куда человек шёл, и открывает его прошлый кабинет;
# нужный она узнаёт только из sso_account_id, а вошедшего с этим адресом отправляет туда же. Поэтому развилка здесь.
Rails.application.routes.append do
  get '/jeli/cabinets/:id', constraints: { id: /\d+/ }, format: false, to: redirect(status: 302) { |params, request|
    path = request.cookies.key?('cw_d_session_info') ? "accounts/#{params[:id]}/dashboard" : "login?sso_account_id=#{params[:id]}"
    "#{ENV.fetch('FRONTEND_URL')}/app/#{path}"
  }
end

# Ссылка из приглашения одноразовая, но люди и дальше входят через письмо. Сработавшая ведёт на вход, а не на форму пароля;
# у кого вход уже выполнен, того форма входа сама пускает в кабинет.
Rails.application.routes.prepend do
  used = lambda do |request|
    token = request.query_parameters['reset_password_token'].to_s
    token.present? && User.with_reset_password_token(token).nil?
  end
  get '/app/auth/password/edit', constraints: used, format: false, to: redirect("#{ENV.fetch('FRONTEND_URL')}/app/login", status: 302)
end
