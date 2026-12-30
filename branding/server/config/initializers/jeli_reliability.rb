# Sidekiq OSS забирает задачу из очереди до выполнения: убитый процесс (OOM, docker kill)
# уносит её с собой. Помним начатые задачи в Redis и возвращаем те, чей процесс умер.
class JeliInflight
  include Sidekiq::ServerMiddleware
  include Sidekiq::Component
  attr_accessor :config

  KEY = 'jeli:inflight'.freeze
  # Только доставка: повтор рассылок и ночных задач опаснее потери.
  TRACKED = /\A(Webhooks::|Jeli::|SendReplyJob|EventDispatcherJob|WebhookJob|ActionMailer::MailDeliveryJob)/
  # Задача, которая сама роняет процесс, не должна ронять его вечно.
  MAX_RETURNS = 2
  # Удалить запись и вернуть задачу одним действием: иначе сбой между ними снова её потеряет.
  RETURN = "if redis.call('HDEL', KEYS[1], ARGV[1]) == 1 then return redis.call('RPUSH', KEYS[2], ARGV[2]) end".freeze
  BURY = "if redis.call('HDEL', KEYS[1], ARGV[1]) == 1 then return redis.call('ZADD', 'dead', ARGV[2], ARGV[3]) end".freeze

  # Выполнены, но запись не удалилась: Redis в этот миг лежал.
  DONE = Concurrent::Map.new

  # ponytail: между BRPOP и HSET остаётся доля миллисекунды; полностью закрывает только super_fetch из Sidekiq Pro.
  def call(_worker, job, _queue)
    return yield unless TRACKED.match?(job['wrapped'].to_s)

    remember(job)
    begin
      result = yield
      DONE[job['jid']] = true
      result
    ensure
      forget(job['jid'])
    end
  end

  def recover
    running = Sidekiq::Processor::WORK_STATE.dup.values.map { |work| Sidekiq.load_json(work[:payload])['jid'] }
    redis { |conn| conn.hgetall(KEY) }.each do |jid, raw|
      next forget(jid) if DONE.key?(jid)

      entry = Sidekiq.load_json(raw)
      give_back(jid, entry['job']) if lost?(entry, running.include?(jid))
    end
  end

  private

  # Задача уже только у нас в памяти: пока Redis перезапускается, ждём его, а не роняем её.
  def remember(job)
    attempts ||= 0
    redis { |conn| conn.hset(KEY, job['jid'], Sidekiq.dump_json('owner' => identity, 'at' => Time.now.to_i, 'job' => job)) }
  rescue RedisClient::Error
    raise if (attempts += 1) > 60

    sleep 1
    retry
  end

  def forget(jid)
    redis { |conn| conn.hdel(KEY, jid) }
    DONE.delete(jid)
  rescue RedisClient::Error => e
    logger.warn("Jeli: запись о задаче #{jid} не удалена: #{e.class}")
  end

  # Своя задача потеряна, если её никто не выполняет: упала вместе с Redis и не попала в повторы.
  # В контейнере один Sidekiq: то же имя машины с другим номером запуска уже не вернётся.
  def lost?(entry, running)
    owner = entry['owner']
    return !running && entry['at'] < Time.now.to_i - 60 if owner == identity
    return true if owner.rpartition(':').first.rpartition(':').first == hostname

    redis { |conn| conn.exists(owner) }.zero?
  end

  def give_back(jid, job)
    returns = job['jeli_returns'].to_i + 1
    job = job.merge('jeli_returns' => returns)
    logger.warn("Jeli: #{job['wrapped']} #{jid} осталась после убитого процесса, возврат #{returns}")
    if returns <= MAX_RETURNS
      redis { |conn| conn.call('EVAL', RETURN, 2, KEY, "queue:#{job['queue']}", jid, Sidekiq.dump_json(job)) }
    else
      job = job.merge('failed_at' => Time.now.to_f, 'error_class' => 'JeliInflight', 'error_message' => 'Процесс падал на этой задаче')
      buried = redis { |conn| conn.call('EVAL', BURY, 1, KEY, jid, Time.now.to_f.to_s, Sidekiq.dump_json(job)) }
      JeliDeadJobMail.call(job, nil) if buried
    end
  end
end

# Задача исчерпала повторы: письмо суперадминам, не чаще раза в полчаса. Без текста ошибки: в нём бывают токены.
module JeliDeadJobMail
  def self.call(job, error)
    return unless Sidekiq.redis { |conn| conn.set('jeli:dead_mail', 1, 'NX', 'EX', 1800) }

    ActionMailer::Base.mail(
      from: ENV.fetch('MAILER_SENDER_EMAIL', nil),
      to: SuperAdmin.pluck(:email),
      subject: "Jeli: задача не выполнена, #{job['wrapped'] || job['class']}",
      content_type: 'text/plain; charset=UTF-8',
      body: "Задача: #{job['wrapped'] || job['class']}\nОшибка: #{error&.class || job['error_class']}\n" \
            "Повторы закончились, сама она больше не запустится.\n" \
            "Открыть и повторить: #{ENV.fetch('FRONTEND_URL', nil)}/monitoring/sidekiq/morgue\n" \
            'Следующие полчаса писем не будет, даже если таких задач несколько.'
    ).deliver_now
  rescue StandardError => e
    Rails.logger.error("Jeli: письмо о сбое не ушло: #{e.class}")
  end
end

Sidekiq.configure_server do |config|
  config.server_middleware { |chain| chain.prepend JeliInflight }
  config.death_handlers << ->(job, error) { JeliDeadJobMail.call(job, error) }
  inflight = JeliInflight.new.tap { |item| item.config = config }
  config.on(:beat) { inflight.recover }
end

Rails.application.config.to_prepare do
  Messages::MessageBuilder.prepend(Jeli::MessageOnce)

  controller = Api::V1::Accounts::Conversations::MessagesController
  raise 'Chatwoot: нет claim_message_retry' unless controller.private_method_defined?(:claim_message_retry)

  controller.prepend(Module.new do
    private

    def claim_message_retry
      return super if message.content_attributes['client_echo_id'].blank?

      # Сток очищает атрибуты. Вернём номер до снятия замка, чтобы повторный POST нашёл тот же ответ.
      message.with_lock do
        echo_id = message.content_attributes['client_echo_id']
        next false unless super

        message.update!(content_attributes: { client_echo_id: echo_id }) if echo_id.present?
        true
      end
    end
  end)
end

Rails.application.routes.append do
  get '/jeli/health', to: 'jeli/health#show'
end
