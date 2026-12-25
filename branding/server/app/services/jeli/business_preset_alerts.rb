# В кабинетах с нашим набором о каждом сообщении клиента узнают все, кто видит диалог, и каждый один раз.
# Сток будит только ответственного, а ответственным назначает только того, кто сейчас на месте.
class Jeli::BusinessPresetAlerts
  STOCK = %w[conversation_assignment].freeze
  EMAIL = %w[conversation_creation conversation_mention].freeze
  PUSH = (STOCK + EMAIL + %w[assigned_conversation_new_message participating_conversation_new_message]).freeze

  class << self
    def on?(account)
      account.internal_attributes.key?(Jeli::BusinessPreset::LEDGER)
    end

    # Настройки не повод терять набор или приглашение. Не вышло: останутся стоковые до следующего вызова набора.
    # Своя точка отката: ошибка базы не должна испортить транзакцию вызывающего.
    def adopt_safely(account_id)
      ActiveRecord::Base.transaction(requires_new: true) { adopt(account_id) }
    rescue StandardError => e
      ChatwootExceptionTracker.new(e).capture_exception
    end

    # Меняет только настройку, которую человек ни разу не сохранял. Вызывают двое: набор, уже записав себя в кабинет,
    # и новый участник, уже сохранив настройку. Кто бы ни пришёл вторым, он видит работу первого.
    def adopt(account_id)
      return unless on?(Account.find(account_id))

      NotificationSetting.where(account_id: account_id, push_flags: flags(STOCK), email_flags: flags(STOCK))
                         .where('updated_at = created_at')
                         .update_all(push_flags: flags(PUSH), email_flags: flags(EMAIL), updated_at: Time.current)
    end

    private

    def flags(types)
      types.sum { |type| 1 << (Notification.notification_types.fetch(type) - 1) }
    end
  end

  def initialize(message)
    @message = message
    @conversation = message.conversation
  end

  # assigned: кого только что назначил автомат. Он узнаёт о назначении, если об этом сообщении ещё не слышал.
  def perform(assigned: nil)
    # Задачи о сообщении и о назначении идут одновременно: без очереди обе решили бы, что они первые.
    @conversation.with_lock do
      (assigned ? [assigned] : recipients).each { |user| notify(user, assigned) }
    end
  end

  private

  def first?
    return @first if defined?(@first)

    @first = @conversation.messages.incoming.where(id: ...@message.id).none?
  end

  def recipients
    # Ответственный мог уйти домой или потерять доступ к каналу: остальные узнают и при нём.
    ((@conversation.pending? ? [] : @conversation.inbox.members.to_a) + watchers).uniq
  end

  # Им сток пишет и сам: ответственный и участники диалога.
  def watchers
    [@conversation.assignee, *@conversation.conversation_participants.map(&:user)].compact
  end

  def notify(user, assigned)
    return if @conversation.notifications.exists?(user: user, secondary_actor: @message)
    return unless (type = type_for(user, assigned))

    NotificationBuilder.new(notification_type: type, user: user, account: @conversation.account,
                            primary_actor: @conversation, secondary_actor: @message).perform
  end

  # Из подходящих видов берём тот, что человек себе включил. Ничего не включил: как в стоке, запись без пуша, и только своим.
  def type_for(user, assigned)
    mine = user == @conversation.assignee
    own = mine ? 'assigned_conversation_new_message' : 'participating_conversation_new_message'
    types = [('conversation_creation' if first?), ('conversation_assignment' if assigned), own,
             ('conversation_assignment' if first? && mine)].compact
    setting = user.notification_settings.find_by(account_id: @conversation.account_id)
    chosen = %w[push email].filter_map { |way| types.find { |type| setting&.public_send("#{way}_#{type}?") } }.first
    chosen || (own if watchers.include?(user))
  end

  # Отдельной задачей: повтор после сбоя не должен второй раз запускать правила и автоответы того же события.
  class Job < ApplicationJob
    queue_as :critical

    def perform(message, assigned: nil)
      Jeli::BusinessPresetAlerts.new(message).perform(assigned: assigned)
    end
  end

  # AccountUser
  module Member
    def create_notification_setting
      super
      Jeli::BusinessPresetAlerts.adopt_safely(account_id)
    end
  end

  # NotificationListener
  module Listener
    # О новом диалоге говорит его первое сообщение: Telegram создаёт диалог раньше текста и файла,
    # а диалог, начатый самим владельцем с телефона, новостью не является.
    def conversation_created(event)
      super unless Jeli::BusinessPresetAlerts.on?(event.data[:conversation].account)
    end

    # ponytail: только автоназначение V2, оно включено у всех новых кабинетов; старое не оставляет подписи.
    def assignee_changed(event)
      conversation = event.data[:conversation]
      automatic = [Inbox, AssignmentPolicy].include?(event.data[:performed_by].class)
      return super unless automatic && Jeli::BusinessPresetAlerts.on?(conversation.account)

      message = conversation.messages.incoming.last
      return if message.nil? || conversation.assignee.nil? || event.data[:notifiable_assignee_change].blank?

      Job.perform_later(message, assigned: conversation.assignee)
    end
  end

  # Messages::NewMessageNotificationService
  module NewMessage
    def perform
      return super unless message.notifiable? && Jeli::BusinessPresetAlerts.on?(account)
      return Job.perform_later(message) if message.incoming?

      # Исходящее без отправителя: владелец ответил со своего телефона или сработало правило.
      super if sender
    end
  end

  # Notification::EmailNotificationService
  module Letter
    private

    def user_subscribed_to_notification?
      super && (!Jeli::BusinessPresetAlerts.on?(notification.account) || letter_due?)
    end

    # Не тому, кто сейчас в кабинете, и не чаще раза в час на диалог. Повтор той же задачи письмо не теряет.
    def letter_due?
      return false if !notification.conversation_mention? &&
                      OnlineStatusTracker.get_presence(notification.account_id, 'User', notification.user_id)

      key = "jeli_alert_letter:#{notification.primary_actor_id}:#{notification.user_id}"
      Redis::Alfred.set(key, notification.id, nx: true, ex: 1.hour.to_i) || Redis::Alfred.get(key) == notification.id.to_s
    end
  end

  # Notification. Очередь работает на языке того, кто поставил задачу, а у Telegram это английский.
  module Push
    def push_message_title
      Jeli::BusinessPresetAlerts.on?(account) ? I18n.with_locale(:ru) { super } : super
    end

    def push_message_body
      return super unless Jeli::BusinessPresetAlerts.on?(account)

      I18n.with_locale(:ru) { secondary_actor.is_a?(Message) ? message_body(secondary_actor) : super }
    end

    private

    # Telegram без фамилии даёт «Айгуль » с пробелом.
    def sender_name(actor)
      Jeli::BusinessPresetAlerts.on?(account) ? super.squish : super
    end
  end

  # DashboardController. Кнопка письма у того, кто не вошёл: сток после входа открывает список, а не диалог.
  # ponytail: вход по коду 2FA или через Google всё равно ведёт в список, это решает собранный кабинет.
  module Door
    CHAT = %r{\A/app/accounts/(\d+)/conversations/(\d+)/?\z}

    def self.prepended(controller)
      controller.before_action :remember_chat, only: :index
    end

    private

    def remember_chat
      account_id, chat_id = request.path.match(CHAT)&.captures
      return if chat_id.nil? || cookies[:cw_d_session_info].present?

      redirect_to "/app/login?#{{ sso_account_id: account_id, sso_conversation_id: chat_id }.to_query}"
    end
  end
end
