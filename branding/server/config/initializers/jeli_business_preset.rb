Rails.application.config.to_prepare do
  MessageTemplates::HookExecutionService.prepend(Jeli::BusinessPresetSilence)
  AgentBuilder.prepend(Jeli::BusinessPresetTeam)
  Labels::UpdateService.prepend(Jeli::BusinessPresetLabelRename)
end
