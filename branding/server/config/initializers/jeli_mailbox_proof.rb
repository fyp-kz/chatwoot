Rails.application.config.to_prepare do
  Api::V1::AccountsController.prepend(Jeli::MailboxProof::Signup)
  DeviseOverrides::ConfirmationsController.prepend(Jeli::MailboxProof::Confirmation)
end
