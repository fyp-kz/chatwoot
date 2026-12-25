class Jeli::WhatsappRequestMailer < ApplicationMailer
  def notify(team, phone)
    account = params[:account]
    mail(to: team, subject: "Заявка на WhatsApp: кабинет #{account.id}") do |format|
      format.text { render plain: "Просят подключить WhatsApp.\n\nКабинет: #{account.name} (номер #{account.id})\nТелефон: #{phone}\n" }
    end
  end
end
