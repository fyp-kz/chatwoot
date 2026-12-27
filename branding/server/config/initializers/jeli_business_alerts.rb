Rails.application.config.to_prepare do
  AccountUser.prepend(Jeli::BusinessPresetAlerts::Member)
  NotificationListener.prepend(Jeli::BusinessPresetAlerts::Listener)
  Messages::NewMessageNotificationService.prepend(Jeli::BusinessPresetAlerts::NewMessage)
  Notification::EmailNotificationService.prepend(Jeli::BusinessPresetAlerts::Letter)
  Notification.prepend(Jeli::BusinessPresetAlerts::Push)
  DashboardController.prepend(Jeli::BusinessPresetAlerts::Door)
  AgentNotifications::ConversationNotificationsMailer.prepend(Jeli::BusinessPresetAlertsLetter)
end
