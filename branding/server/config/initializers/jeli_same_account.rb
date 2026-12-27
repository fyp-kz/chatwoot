Rails.application.config.to_prepare do
  [Conversation, Inbox, InboxMember, Webhook].each { |model| model.include(Jeli::SameAccount) }

  # Имя у человека одно на все кабинеты. Состоит ещё где-то: меняет его только он сам, роль меняется как раньше.
  Api::V1::Accounts::AgentsController.prepend(Module.new do
    private

    def agent_params
      return super if action_name != 'update' || @agent == Current.user || @agent.account_users.one?

      super.except(:name)
    end
  end)
end
