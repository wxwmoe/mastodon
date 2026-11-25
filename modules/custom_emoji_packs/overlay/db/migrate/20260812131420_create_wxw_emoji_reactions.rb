# frozen_string_literal: true

class CreateWxwEmojiReactions < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    add_column :wxw_emoji_packs, :reaction_tray, :boolean, default: false, null: false, if_not_exists: true
    add_check_constraint :wxw_emoji_packs, 'NOT reaction_tray OR user_id IS NOT NULL',
                         name: 'wxw_reaction_tray_owner', validate: false, if_not_exists: true
    validate_check_constraint :wxw_emoji_packs, name: 'wxw_reaction_tray_owner'
    index_name = 'one_wxw_reaction_tray_per_user'
    index = connection.indexes(:wxw_emoji_packs).find { |item| item.name == index_name }
    unless index&.valid?
      remove_index :wxw_emoji_packs, name: index_name, algorithm: :concurrently if index
      add_index :wxw_emoji_packs, :user_id, unique: true, where: 'reaction_tray', name: index_name, algorithm: :concurrently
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
