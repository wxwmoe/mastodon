# frozen_string_literal: true

class RetainPendingWxwReactions < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    add_column :wxw_status_reactions, :pending_status_uri, :text, if_not_exists: true
    add_column :wxw_status_reactions, :retry_at, :datetime, if_not_exists: true
    indexes = connection.indexes(:wxw_status_reactions).index_by(&:name)
    { pending_status_uri: 'index_wxw_reactions_on_pending_uri', retry_at: 'index_wxw_reactions_on_retry_at' }.each do |column, name|
      index = indexes[name]
      next if index&.valid?

      remove_index :wxw_status_reactions, name: name, algorithm: :concurrently if index
      add_index :wxw_status_reactions, column, where: "#{column} IS NOT NULL", name: name, algorithm: :concurrently
    end
  end

  def down
    raise ActiveRecord::IrreversibleMigration, 'Removing these columns would discard pending reactions.'
  end
end
