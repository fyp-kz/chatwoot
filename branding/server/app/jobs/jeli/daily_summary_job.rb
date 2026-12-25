class Jeli::DailySummaryJob < ApplicationJob
  queue_as :scheduled_jobs

  # Без кабинета раздаёт по задаче на кабинет: сбой одного не мешает остальным.
  def perform(account = nil)
    return Account.active.find_each { |item| self.class.perform_later(item) } unless account

    day = Jeli::DailySummary::ZONE.today
    return if Jeli::DailySummary.new(account, day).blank?

    account.administrators.where.not(confirmed_at: nil).find_each { |user| send_once(account, user, day) }
  end

  private

  # Письмо ставится в очередь под той же блокировкой, что и отметка: ни второго письма, ни потерянного.
  def send_once(account, user, day)
    Jeli::DailySummary.change(account) do |state|
      next if state['off'].include?(user.id) || state['sent'][user.id.to_s] == day.iso8601

      state['sent'][user.id.to_s] = day.iso8601
      Jeli::DailySummaryMailer.with(account: account).letter(user, day).deliver_later
    end
  end
end
