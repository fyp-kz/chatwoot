# Стоковый приглашённый не состоит ни в одном канале и видит пустой кабинет.
# В кабинетах с нашим набором он сразу во всех каналах. Один раз: убранного владельцем никто не возвращает.
module Jeli::BusinessPresetTeam
  private

  def create_account_user
    super.tap do
      next unless account.internal_attributes.key?(Jeli::BusinessPreset::LEDGER)

      account.inboxes.each { |inbox| inbox.add_members([@user.id] - inbox.member_ids) }
    end
  end
end
