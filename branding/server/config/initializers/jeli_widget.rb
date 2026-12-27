Rails.application.config.to_prepare do
  Api::V1::Widget::MessagesController.prepend(Jeli::WidgetOnce::Messages)
  Api::V1::Widget::ConversationsController.prepend(Jeli::WidgetOnce::Conversations)
end
