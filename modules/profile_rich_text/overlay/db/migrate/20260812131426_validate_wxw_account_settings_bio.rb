# frozen_string_literal: true

class ValidateWxwAccountSettingsBio < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    unless check_constraint_exists?(:wxw_account_settings, name: 'wxw_account_settings_bio')
      add_check_constraint :wxw_account_settings, <<~SQL.squish, name: 'wxw_account_settings_bio', validate: false
        NOT (settings ? 'bio') OR (
          jsonb_typeof(settings->'bio') = 'object'
          AND jsonb_typeof(settings->'bio'->'format') = 'string'
          AND settings->'bio'->>'format' <> ''
        ) IS TRUE
      SQL
    end

    validate_check_constraint :wxw_account_settings, name: 'wxw_account_settings_bio'
  end

  def down
    remove_check_constraint :wxw_account_settings, name: 'wxw_account_settings_bio', if_exists: true
  end
end
