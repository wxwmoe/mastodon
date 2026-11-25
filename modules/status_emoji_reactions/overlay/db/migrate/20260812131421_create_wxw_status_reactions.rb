# frozen_string_literal: true

class CreateWxwStatusReactions < ActiveRecord::Migration[8.1]
  def change
    create_table :wxw_status_reactions do |t|
      t.references :account, null: false, foreign_key: { on_delete: :cascade }
      t.references :favourite, index: { unique: true }, foreign_key: { on_delete: :nullify }
      t.references :custom_emoji, foreign_key: { on_delete: :nullify }
      t.bigint :status_id
      t.datetime :reacted_at
      t.datetime :expires_at
      t.index "status_id, (COALESCE(name, '❤')), reacted_at, id", where: "favourite_id IS NOT NULL", name: "index_wxw_reactions_on_status_name_arrival"
      t.index [:expires_at, :id], where: "expires_at IS NOT NULL"
      t.string :name
      t.jsonb :payload
      t.text :activity_uri, null: false
      t.jsonb :inboxes, null: false, default: []
      t.index [:account_id, :activity_uri], unique: true
    end

    create_table :wxw_status_reaction_counts, primary_key: [:status_id, :name] do |t|
      t.references :status, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.string :name, null: false
      t.bigint :count, null: false
      t.check_constraint "count >= 0", name: "wxw_reaction_count_nonnegative"
    end

    reversible do |direction|
      # The functions and triggers operate on the new extension tables.
      direction.up { safety_assured { execute Rails.root.join('db/wxw_status_reaction_counts.sql').read } }
      direction.down do
        execute "DROP FUNCTION wxw_retire_deleted_reaction() CASCADE"
        execute "DROP FUNCTION wxw_adjust_reaction_count(bigint, text, integer)"
      end
    end

    create_table :wxw_status_reaction_deliveries do |t|
      t.references :account, null: false, foreign_key: { on_delete: :cascade }
      t.text :inbox, null: false
      t.jsonb :payload, null: false
      # Like.object and Undo.object.object name the same original post. Frame the
      # variable-length inbox so URLs cannot overlap when deriving the queue key.
      t.virtual :ordering_key, type: :uuid, as: "md5(account_id::text || ':' || length(inbox)::text || ':' || inbox || COALESCE(payload #>> '{object,object}', payload->>'object'))::uuid", stored: true
      t.integer :attempts
      t.datetime :available_at, null: false, default: -> { 'CURRENT_TIMESTAMP' }
      t.index [:account_id, :inbox, :id]
      t.index [:ordering_key, :id]
      t.index [:available_at, :id]
    end
  end
end
