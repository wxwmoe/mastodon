create_table "wxw_account_settings", primary_key: "account_id", id: :bigint, default: nil, force: :cascade do |t|
  t.jsonb "settings", default: {}, null: false
  t.check_constraint "jsonb_typeof(settings) = 'object' AND settings <> '{}'::jsonb", name: "wxw_account_settings_object"
  t.check_constraint "NOT (settings ? 'is_cat') OR settings->'is_cat' = 'true'::jsonb", name: "wxw_account_settings_is_cat"
end

add_foreign_key "wxw_account_settings", "accounts", column: "account_id", on_delete: :cascade
