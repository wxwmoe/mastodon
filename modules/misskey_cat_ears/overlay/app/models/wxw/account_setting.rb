# frozen_string_literal: true

class Wxw::AccountSetting < ApplicationRecord
  self.table_name = 'wxw_account_settings'

  belongs_to :account, inverse_of: :wxw_account_setting

  def self.write_key(account_id, key, value)
    return remove_key(account_id, key.to_s) if value.nil?

    upsert(
      { account_id: account_id, settings: { key.to_s => value } },
      unique_by: :account_id,
      on_duplicate: Arel.sql('settings = wxw_account_settings.settings || EXCLUDED.settings')
    )
  end

  def self.remove_key(account_id, key)
    transaction do
      record = lock.find_by(account_id: account_id)
      next unless record&.settings&.key?(key)

      remaining = record.settings.except(key)
      if remaining.empty?
        record.destroy!
      else
        record.update!(settings: remaining)
      end
    end
  end
  private_class_method :remove_key
end
