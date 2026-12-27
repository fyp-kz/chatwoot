class Jeli::DailySummaryUnsubscribesController < ActionController::Base
  # Право даёт подпись в ссылке, вход и cookie не участвуют; почта шлёт POST без нашей страницы.
  skip_forgery_protection
  layout false
  before_action :find_member

  def show; end

  def update
    Jeli::DailySummary.change(@account) do |state|
      params[:on] ? state['off'].delete(@member.user_id) : state['off'] |= [@member.user_id]
    end
    render :show
  end

  private

  def find_member
    @member = AccountUser.find_signed(params[:token], purpose: Jeli::DailySummary::KEY)
    @account = @member&.account
    render :missing, status: :not_found unless @account
  end
end
