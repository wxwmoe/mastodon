create_table "wxw_status_reactions", force: :cascade do |t|
  t.references :account, null: false
  t.references :favourite, index: { unique: true }
  t.references :custom_emoji
  t.bigint :status_id
  t.datetime :reacted_at
  t.datetime :expires_at
  t.index [:status_id, :name, :reacted_at, :id], where: "favourite_id IS NOT NULL AND name IS NOT NULL", name: "index_wxw_reactions_on_named_arrival"
  t.index [:expires_at, :id], where: "expires_at IS NOT NULL"
  t.string :name
  t.jsonb :payload
  t.text :activity_uri, null: false
  t.text :pending_status_uri
  t.datetime :retry_at
  t.jsonb :inboxes, null: false, default: []
  t.index [:account_id, :activity_uri], unique: true
  t.index :pending_status_uri, where: 'pending_status_uri IS NOT NULL', name: 'index_wxw_reactions_on_pending_uri'
  t.index :retry_at, where: 'retry_at IS NOT NULL', name: 'index_wxw_reactions_on_retry_at'
end
add_foreign_key :wxw_status_reactions, :accounts, on_delete: :cascade
add_foreign_key :wxw_status_reactions, :favourites, on_delete: :nullify
add_foreign_key :wxw_status_reactions, :custom_emojis, on_delete: :nullify

create_table "wxw_status_reaction_counts", force: :cascade, primary_key: [:status_id, :name] do |t|
  t.bigint :status_id, null: false
  t.string :name, null: false
  t.bigint :count, null: false
  t.check_constraint "count >= 0", name: "wxw_reaction_count_nonnegative"
end
add_foreign_key :wxw_status_reaction_counts, :statuses, on_delete: :cascade

execute Rails.root.join('db/wxw_status_reaction_counts.sql').read

create_table "wxw_status_reaction_deliveries", force: :cascade do |t|
  t.references :account, null: false
  t.text :inbox, null: false
  t.jsonb :payload, null: false
  t.virtual :ordering_key, type: :uuid, as: "md5(account_id::text || ':' || length(inbox)::text || ':' || inbox || COALESCE(payload #>> '{object,object}', payload->>'object'))::uuid", stored: true
  t.integer :attempts
  t.datetime :available_at, null: false, default: -> { "CURRENT_TIMESTAMP" }
  t.index [:account_id, :inbox, :id]
  t.index [:ordering_key, :id]
  t.index [:available_at, :id]
end
add_foreign_key :wxw_status_reaction_deliveries, :accounts, on_delete: :cascade
