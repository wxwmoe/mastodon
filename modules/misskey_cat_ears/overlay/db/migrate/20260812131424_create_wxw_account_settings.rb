# frozen_string_literal: true

class CreateWxwAccountSettings < ActiveRecord::Migration[8.1]
  def change
    create_table :wxw_account_settings, primary_key: :account_id, id: :bigint, default: nil do |t| # rubocop:disable Rails/CreateTableWithTimestamps
      t.jsonb :settings, null: false, default: {}
      t.foreign_key :accounts, column: :account_id, on_delete: :cascade
      t.check_constraint "jsonb_typeof(settings) = 'object' AND settings <> '{}'::jsonb", name: 'wxw_account_settings_object'
      t.check_constraint "NOT (settings ? 'is_cat') OR settings->'is_cat' = 'true'::jsonb", name: 'wxw_account_settings_is_cat'
    end
  end
end
