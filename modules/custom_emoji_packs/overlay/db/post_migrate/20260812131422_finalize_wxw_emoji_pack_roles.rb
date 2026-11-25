# frozen_string_literal: true

class FinalizeWxwEmojiPackRoles < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  class Pack < ActiveRecord::Base
    self.table_name = 'wxw_emoji_packs'
  end

  def up
    # Older Web and Sidekiq processes could create packs after the pre-deployment backfill.
    Pack.where(role: nil).in_batches { |batch| batch.update_all('role = CASE WHEN user_id IS NULL THEN 0 ELSE 1 END') }
    add_check_constraint :wxw_emoji_packs, 'role IS NOT NULL', name: 'wxw_emoji_pack_role_present', validate: false, if_not_exists: true
    validate_check_constraint :wxw_emoji_packs, name: 'wxw_emoji_pack_role_present'
    change_column_null :wxw_emoji_packs, :role, false
    remove_check_constraint :wxw_emoji_packs, name: 'wxw_emoji_pack_role_present'

    add_foreign_key :wxw_emoji_packs, :wxw_emoji_sections, column: :section_id, on_delete: :restrict, validate: false, if_not_exists: true
    Pack.where.not(section_id: nil).where('NOT EXISTS (SELECT 1 FROM wxw_emoji_sections WHERE id = wxw_emoji_packs.section_id)')
        .in_batches { |batch| batch.update_all(section_id: nil) }
    validate_foreign_key :wxw_emoji_packs, :wxw_emoji_sections, column: :section_id
  end

  def down
    remove_foreign_key :wxw_emoji_packs, :wxw_emoji_sections, column: :section_id
    change_column_null :wxw_emoji_packs, :role, true
  end
end
