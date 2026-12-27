/* global axios */
import ApiClient from 'dashboard/api/ApiClient';

class JeliAPI extends ApiClient {
  constructor() {
    super('jeli', { accountScoped: true });
  }

  widgetStatus(inboxId) {
    return axios.get(`${this.url}/widget_status`, {
      params: { inbox_id: inboxId },
    });
  }

  requestWhatsapp(phone) {
    return axios.post(`${this.url}/whatsapp_request`, { phone });
  }
}

export default new JeliAPI();
