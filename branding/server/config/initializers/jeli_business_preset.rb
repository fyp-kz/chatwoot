Rails.application.config.to_prepare do
  MessageTemplates::HookExecutionService.prepend(Jeli::BusinessPresetSilence)
end
