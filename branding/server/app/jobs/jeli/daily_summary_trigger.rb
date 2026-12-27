module Jeli::DailySummaryTrigger
  # Четыре часа подряд: сервер мог стоять в 9:00, а второе письмо за день не уйдёт.
  HOURS = (9..12)

  def perform
    super
    return unless ENV['JELI_DAILY_SUMMARY'] == 'true' && HOURS.cover?(Jeli::DailySummary::ZONE.now.hour)

    Jeli::DailySummaryJob.perform_later
  end
end
