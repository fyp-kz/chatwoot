# Стоковые /health и /api зелёные и без базы, и без Sidekiq. Здесь отказ виден как 503.
class Jeli::HealthController < ActionController::API
  QUEUES = %w[critical high default].freeze
  MAX_WAIT = 120

  def show
    state = {
      database: probe { ActiveRecord::Base.connection.select_value('SELECT 1') == 1 },
      worker: probe { Sidekiq::ProcessSet.new.size.positive? },
      queue: probe { QUEUES.all? { |name| Sidekiq::Queue.new(name).latency < MAX_WAIT } }
    }
    render json: state, status: state.values.all?('ok') ? :ok : :service_unavailable
  end

  private

  def probe
    yield ? 'ok' : 'failing'
  rescue StandardError
    'failing'
  end
end
