ActiveRecord::Base.transaction do
  InstallationConfig.find_by!(name: 'ENABLE_ACCOUNT_SIGNUP').update!(value: true)
  [SuperAdmin, User].each do |klass|
    email = klass == SuperAdmin ? 'admin@jeli.test' : 'owner@jeli.test'
    next if User.exists?(email: email)

    user = klass.new(name: "Jeli #{klass}", email: email, password: ENV.fetch('STAND_PASSWORD'))
    user.skip_confirmation!
    user.save!
    next if klass == SuperAdmin

    account = Account.create!(name: 'Jeli Demo')
    AccountUser.create!(account: account, user: user, role: :administrator)
    widget = Channel::WebWidget.create!(account: account, website_url: ENV.fetch('FRONTEND_URL'))
    inbox = Inbox.create!(account: account, channel: widget, name: 'Website')
    InboxMember.create!(inbox: inbox, user: user)
  end
end
Redis::Alfred.delete(Redis::Alfred::CHATWOOT_INSTALLATION_ONBOARDING)
GlobalConfig.clear_cache
