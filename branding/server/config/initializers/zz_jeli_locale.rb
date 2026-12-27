# Вебхуки и фоновые задачи идут без языка запроса, поэтому раньше писали клиентам Jeli по-английски.
# Чего нет в русском словаре, берётся из английского: fallbacks в production.rb посчитаны раньше этой строки.
Rails.application.config.i18n.default_locale = :ru

# Но тексты диалога, пуши и имена посетителей идут на языке кабинета: английские кабинеты остаются английскими.
module JeliAccountLocale
  def self.wrap(*names)
    Module.new do
      names.each do |name|
        define_method(name) do |*args|
          locale = account&.locale
          I18n.with_locale(I18n.locale_available?(locale) ? locale : I18n.locale) { super(*args) }
        end
      end
    end
  end

  module Visitor
    private

    # В стоке посетитель сайта без имени получает английское wild-hill-207.
    def contact_name
      return super if contact_attributes[:name] || account.locale != 'ru'

      I18n.t('jeli_cabinet.visitor', locale: :ru, number: rand(1000..9999))
    end
  end

  # Кабинет с казахской рекламы получает казахские автоответы, поэтому и почту просим по-казахски.
  module EmailCollect
    private

    def ways_to_reach_you_message_params
      kazakh(super, :ways_to_reach_you)
    end

    def email_input_box_template_message_params
      kazakh(super, :email_input_box)
    end

    def kazakh(message, key)
      return message unless Jeli::DailySummary.kazakh?(account)

      message.merge(content: I18n.t("jeli_cabinet.kk.#{key}", locale: :ru))
    end
  end

  # Меню и редактор показывают разделы по этому списку. Кнопка ИИ без ключа OpenAI отвечает ошибкой,
  # а «Справка» новому владельцу не нужна: она появится, когда в кабинете есть хотя бы один сайт справки.
  module VisibleFeatures
    def enabled_features
      hidden = []
      hidden << 'help_center' unless portals.exists?
      hidden << 'captain_tasks' unless hooks.exists?(app_id: 'openai') ||
                                       InstallationConfig.find_by(name: 'CAPTAIN_OPEN_AI_API_KEY')&.value.present?
      super.except(*hidden)
    end
  end
end

Rails.application.config.to_prepare do
  Conversation.prepend(JeliAccountLocale.wrap(:execute_after_update_commit_callbacks, :process_assignment_changes))
  Account.prepend(JeliAccountLocale::VisibleFeatures)
  Notification.prepend(JeliAccountLocale.wrap(:push_message_title, :push_message_body))
  MessageTemplates::Template::CsatSurvey.prepend(JeliAccountLocale.wrap(:message_content))
  MessageTemplates::Template::EmailCollect.prepend(JeliAccountLocale::EmailCollect)
  ContactInboxWithContactBuilder.prepend(JeliAccountLocale::Visitor)
end
