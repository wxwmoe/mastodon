# frozen_string_literal: true

class AllowWxwMfmTextType < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    unless check_constraint_exists?(:wxw_status_settings, name: 'wxw_status_settings_text_type_mfm')
      add_check_constraint :wxw_status_settings,
                           %q{NOT (settings ? 'text_type') OR settings->'text_type' IN ('"markdown"'::jsonb, '"html"'::jsonb, '"mfm"'::jsonb)},
                           name: 'wxw_status_settings_text_type_mfm', validate: false
    end

    validate_check_constraint :wxw_status_settings, name: 'wxw_status_settings_text_type_mfm'
    remove_check_constraint :wxw_status_settings, name: 'wxw_status_settings_text_type', if_exists: true
  end

  def down
    raise ActiveRecord::IrreversibleMigration, 'Existing MFM posts and edits require this format.'
  end
end
