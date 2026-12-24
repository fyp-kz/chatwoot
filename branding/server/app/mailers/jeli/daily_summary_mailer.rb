class Jeli::DailySummaryMailer < ApplicationMailer
  layout false
  # Почта лежит дольше быстрых повторов очереди: снимаем отметку, и письмо уйдёт со следующим часовым запуском.
  rescue_from StandardError, with: :try_next_hour

  # Числа считаются здесь, а не передаются: имена клиентов не попадают в очередь и журнал.
  def letter(user, day)
    @account = params[:account]
    @mark = [user.id.to_s, day.iso8601]
    @summary = Jeli::DailySummary.new(@account, day)
    member = @account.account_users.find_by(user_id: user.id)
    return if member.nil? || @summary.blank? || !smtp_config_set_or_development?

    @unsubscribe_url = "#{ENV.fetch('FRONTEND_URL')}/jeli/letters/#{member.signed_id(purpose: Jeli::DailySummary::KEY)}"
    mail(to: user.email, subject: @summary.subject,
         'List-Unsubscribe' => "<#{@unsubscribe_url}>", 'List-Unsubscribe-Post' => 'List-Unsubscribe=One-Click')
  end

  private

  def try_next_hour(error)
    Jeli::DailySummary.change(params[:account]) { |state| state['sent'].delete_if { |*mark| mark == @mark } }
    ChatwootExceptionTracker.new(error, account: params[:account]).capture_exception
  end
end
