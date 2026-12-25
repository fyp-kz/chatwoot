Rails.application.config.to_prepare do
  [Conversation, Inbox, InboxMember, Webhook].each { |model| model.include(Jeli::SameAccount) }
end
