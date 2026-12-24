Rails.application.routes.append do
  scope '/jeli/letters/:token', controller: 'jeli/daily_summary_unsubscribes', format: false,
                                defaults: { format: 'html' }, constraints: { token: %r{[^/]+} } do
    get '/', action: :show
    post '/', action: :update
  end
end

# Своей записи в расписании нет: откат выпуска не должен оставить в Redis задачу без класса.
Rails.application.config.to_prepare do
  Internal::TriggerHourlyScheduledItemsJob.prepend(Jeli::DailySummaryTrigger)
  Telegram::IncomingMessageService.prepend(Jeli::DailySummaryEcho)
end
