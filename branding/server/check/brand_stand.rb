# Стенд как app.jeli.kz: бренд из настроек, а не Chatwoot. Запуск: stand 1 rails "$(cat branding/server/check/brand_stand.rb)"
{ INSTALLATION_NAME: 'Jeli.kz', BRAND_NAME: 'Jeli.kz', BRAND_URL: 'https://jeli.kz', WIDGET_BRAND_URL: 'https://jeli.kz',
  TERMS_URL: 'https://jeli.kz/terms', PRIVACY_URL: 'https://jeli.kz/privacy', LOGO: '/brand-assets/jeli-logo.png',
  LOGO_DARK: '/brand-assets/jeli-logo-dark.png', LOGO_THUMBNAIL: '/brand-assets/jeli-logo-thumbnail.png',
  DISABLE_META_INBOX_CREATION: true, DISABLE_META_MESSAGE_SENDING: true }.each do |name, value|
  InstallationConfig.find_or_initialize_by(name: name.to_s).update!(value: value)
end
GlobalConfig.clear_cache
puts 'brand ok'
