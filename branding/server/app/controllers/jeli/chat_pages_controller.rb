# Чат без сайта: jeli-адрес, который владелец отправляет клиентам. Внутри стоковый виджет на весь экран.
class Jeli::ChatPagesController < WidgetsController
  def show
    name = (@web_widget.inbox.business_name.presence || @web_widget.inbox.account.name).delete('\\')
    # Только для показа, в базу не пишем.
    @web_widget.inbox.name = name
    @web_widget.welcome_title = name if @web_widget.welcome_title.blank?
    # Тот же ключ переписки, что сайт клиента хранит в cw_conversation: после перезагрузки диалог на месте.
    cookies[cookie_name] = { value: @token, expires: 180.days, httponly: true, same_site: :lax, secure: request.ssl?, path: request.path }
    response.headers['X-Robots-Tag'] = 'noindex'
  end

  private

  def permitted_params
    super.merge(cw_conversation: cookies[cookie_name])
  end

  def cookie_name
    'jeli_chat'
  end

  def set_web_widget
    @web_widget = Channel::WebWidget.find_by(website_token: params[:website_token])
    render_not_found unless @web_widget&.inbox
  end

  def ensure_account_is_active
    render_not_found unless @web_widget.inbox.account.active?
  end

  def render_not_found
    response.headers['X-Robots-Tag'] = 'noindex'
    render :not_found, status: :not_found
  end
end
