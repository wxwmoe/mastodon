# frozen_string_literal: true

class CreateWxwEmojiReactions < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  class Pack < ActiveRecord::Base
    self.table_name = 'wxw_emoji_packs'
  end

  def up
    add_column :wxw_emoji_packs, :role, :integer, limit: 2, if_not_exists: true
    Pack.reset_column_information
    Pack.where(role: nil).in_batches { |batch| batch.update_all('role = CASE WHEN user_id IS NULL THEN 0 ELSE 1 END') }
    add_column :wxw_emoji_favorites, :position, :integer, if_not_exists: true
    add_column :wxw_emoji_packs, :featured_unicode, :string, if_not_exists: true
    add_check_constraint :wxw_emoji_packs, 'num_nonnulls(featured_emoji_id, featured_unicode) <= 1',
                         name: 'wxw_emoji_pack_one_icon', validate: false, if_not_exists: true
    validate_check_constraint :wxw_emoji_packs, name: 'wxw_emoji_pack_one_icon'
    add_check_constraint :wxw_emoji_packs, '(role = 0 AND user_id IS NULL) OR (role IN (1, 2) AND user_id IS NOT NULL)',
                         name: 'wxw_emoji_pack_role_owner', validate: false, if_not_exists: true
    validate_check_constraint :wxw_emoji_packs, name: 'wxw_emoji_pack_role_owner'
    index_name = 'one_wxw_reaction_tray_per_user'
    index = connection.indexes(:wxw_emoji_packs).find { |item| item.name == index_name }
    unless index&.valid?
      remove_index :wxw_emoji_packs, name: index_name, algorithm: :concurrently if index
      add_index :wxw_emoji_packs, :user_id, unique: true, where: 'role = 2', name: index_name, algorithm: :concurrently
    end

    create_table :wxw_emoji_reactions, if_not_exists: true do |t|
      t.references :pack, null: false, index: false, foreign_key: { to_table: :wxw_emoji_packs, on_delete: :cascade }
      t.references :custom_emoji, index: false, foreign_key: { on_delete: :cascade }
      t.string :name
      t.integer :position, null: false
      t.check_constraint 'num_nonnulls(custom_emoji_id, name) = 1', name: 'wxw_emoji_reaction_one_member'
      t.index [:pack_id, :position, :id], name: 'wxw_emoji_reactions_in_order'
      t.index [:custom_emoji_id, :pack_id], unique: true, where: 'custom_emoji_id IS NOT NULL', name: 'wxw_emoji_reactions_unique_custom'
      t.index [:pack_id, :name], unique: true, where: 'name IS NOT NULL', name: 'wxw_emoji_reactions_unique_native'
    end
  end

  def down
    raise ActiveRecord::IrreversibleMigration, 'Removing the reaction tray would discard saved palettes.'
  end
end
