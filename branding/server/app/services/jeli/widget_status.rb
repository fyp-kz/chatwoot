# Встал ли чат на сайт: помним последний чужой сайт, с которого открыли /widget (по Referer).
# ponytail: сайт с политикой no-referrer не увидим, тогда человек проверяет глазами.
module Jeli::WidgetStatus
  extend ActiveSupport::Concern

  included do
    after_action :remember_site, if: -> { instance_of?(WidgetsController) }
  end

  def self.key(inbox_id)
    "JELI::WIDGET_SITE::#{inbox_id}"
  end

  def self.for(inbox_id)
    site = JSON.parse(Redis::Alfred.get(key(inbox_id)) || '{}')
    { seen: site.present?, host: site['host'], at: site['at'] }
  end

  private

  def remember_site
    host = URI.parse(request.referer.to_s).host
    return if host.blank? || [request.host, URI.parse(ENV.fetch('FRONTEND_URL', '')).host].include?(host)

    Redis::Alfred.set(Jeli::WidgetStatus.key(@web_widget.inbox.id), { host: host.first(253), at: Time.current.iso8601 }.to_json)
  rescue URI::InvalidURIError
    nil
  end
end
