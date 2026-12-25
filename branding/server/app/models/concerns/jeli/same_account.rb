# Связанная запись и сотрудник канала должны быть из того же кабинета. Старые строки не трогаем: только новая связь.
module Jeli::SameAccount
  extend ActiveSupport::Concern
  included { validate :jeli_same_account }

  private

  def jeli_same_account
    if is_a?(InboxMember)
      errors.add(:user, :invalid) if new_record? && inbox && !inbox.account.account_users.exists?(user_id: user_id)
      return
    end

    %w[inbox team portal].each do |name|
      next unless has_attribute?("#{name}_id") && will_save_change_to_attribute?("#{name}_id")

      row = public_send(name)
      errors.add(name, :invalid) if row && row.account_id != account_id
    end
  end
end
