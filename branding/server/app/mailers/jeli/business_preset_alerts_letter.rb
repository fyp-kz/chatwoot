# Письма о диалогах: одно оформление на все пять видов, по-русски или по-казахски, во всех кабинетах.
module Jeli::BusinessPresetAlertsLetter
  TYPES = Jeli::BusinessPresetAlerts::PUSH
  TITLES = {
    'conversation_assignment' => ['Вам передали диалог', 'Сізге диалог берілді'],
    'conversation_mention' => ['Вас упомянули в диалоге', 'Сізді диалогта атап өтті']
  }.freeze
  FILES = {
    'image' => %w[Фото Фото], 'video' => %w[Видео Видео], 'audio' => ['Голосовое сообщение', 'Дауыстық хабарлама'],
    'location' => %w[Геопозиция Геолокация], 'contact' => %w[Контакт Контакт]
  }.freeze

  TYPES.each do |type|
    define_method(type) do |conversation, agent, message|
      # Сток не везде передаёт сообщение дальше, а третьим бывает и человек.
      @message = message if message.is_a?(Message)
      super(conversation, agent, message)
    end
  end

  private

  def send_mail_with_liquid(options)
    return super unless TYPES.include?(action_name)

    @kazakh = Jeli::DailySummary.kazakh?(@conversation.account)
    @cabinet = Jeli::DailySummary.clean(@conversation.account.name)
    @title = title
    client = Jeli::DailySummary.clean(@conversation.contact.name) || phone
    @quotes = quotes(client)
    @settings_url = "#{ENV.fetch('FRONTEND_URL')}/app/accounts/#{@conversation.account_id}/profile/settings"
    mail(to: options[:to], subject: [@title, client].compact.join(': ')) do |format|
      format.html { render 'agent_notifications/conversation_notifications_mailer/letter', layout: false }
    end
  end

  # Клиент WhatsApp часто известен только номером, и чистка имён его убирает.
  def phone
    @conversation.contact.then { |contact| [contact.phone_number, contact.name] }.map { |value| value.to_s.squish }
                 .find { |value| value.match?(/\A\+?[\d ()-]{7,20}\z/) }
  end

  def colleague
    @message.sender if @message&.sender.is_a?(User)
  end

  def title
    return pick(*TITLES[action_name]) if TITLES.key?(action_name)

    colleague ? pick('Коллега ответил клиенту', 'Әріптесіңіз клиентке жауап берді') : pick('Новое сообщение', 'Жаңа хабарлама')
  end

  # [[кто, что]]: последнее сообщение клиента и, если письмо о словах коллеги, они
  def quotes(client)
    # Люди пишут мысль по кускам: «Сколько 25 роз?», «Вы тут?». Следующее письмо только через час, поэтому до трёх последних.
    all = @conversation.messages.incoming.reorder(:id)
    last = all.where(created_at: 1.hour.ago..).last(3).presence || all.last(1)
    [([client || pick('Без имени', 'Аты жоқ'), last.map { |message| text(message) }.join("\n")] if last.any?),
     ([Jeli::DailySummary.clean(colleague.available_name) || pick('Коллега', 'Әріптес'), text(@message)] if colleague)].compact
  end

  def text(message)
    files = message.attachments.map { |file| pick(*FILES.fetch(file.file_type, %w[Файл Файл])) }.tally
    files = files.map { |name, count| count > 1 ? "#{name} × #{count}" : name }.join(', ')
    # Упоминание хранится ссылкой: [@Имя](mention://…)
    words = message.content.to_s.gsub(%r{\[(@[^\]]*)\]\(mention://[^)]*\)}, '\1').strip.truncate(600, omission: '…')
    [files, words].compact_blank.join("\n").presence || pick('Сообщение без текста', 'Мәтінсіз хабарлама')
  end

  def pick(russian, kazakh)
    @kazakh ? kazakh : russian
  end

  def self.prepended(mailer)
    mailer.helper_method :pick
  end
end
