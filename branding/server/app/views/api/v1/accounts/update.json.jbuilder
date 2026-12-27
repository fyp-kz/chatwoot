json.partial! 'api/v1/models/account', formats: [:json], resource: @account
# Дальше своё: заявка на WhatsApp видна кабинету и после перезагрузки. Второй блок Jbuilder дополняет первый.
if (request = @account.custom_attributes['whatsapp_request']).present?
  json.custom_attributes { json.whatsapp_request request }
end
