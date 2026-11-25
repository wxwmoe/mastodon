create_table "wxw_emoji_packs", force: :cascade do |t|
  t.integer "role", limit: 2, null: false
  t.index ["user_id"], name: "one_wxw_reaction_tray_per_user", unique: true, where: "role = 2"
  t.check_constraint "(role = 0 AND user_id IS NULL) OR (role IN (1, 2) AND user_id IS NOT NULL)", name: "wxw_emoji_pack_role_owner"
  t.datetime "created_at", null: false
  t.bigint "custom_emoji_category_id"
  t.boolean "default_enabled", default: false, null: false
  t.bigint "featured_emoji_id"
  t.string "featured_unicode"
  t.check_constraint "num_nonnulls(featured_emoji_id, featured_unicode) <= 1", name: "wxw_emoji_pack_one_icon"
  t.string "name", default: "", null: false
  t.integer "position", default: 0, null: false
  t.bigint "section_id"
  t.datetime "updated_at", null: false
  t.bigint "user_id"
  t.index ["custom_emoji_category_id"], name: "index_wxw_emoji_packs_on_custom_emoji_category_id", unique: true
  t.index ["featured_emoji_id"], name: "index_wxw_emoji_packs_on_featured_emoji_id"
  t.index ["section_id"], name: "index_wxw_emoji_packs_on_section_id"
  t.index ["user_id"], name: "index_wxw_emoji_packs_on_user_id"
  t.check_constraint "(user_id IS NULL AND custom_emoji_category_id IS NOT NULL) OR (user_id IS NOT NULL AND custom_emoji_category_id IS NULL AND section_id IS NULL)", name: "wxw_emoji_packs_owner_and_category"
end

create_table "wxw_emoji_favorites", force: :cascade do |t|
  t.datetime "created_at", null: false
  t.bigint "custom_emoji_id", null: false
  t.integer "position"
  t.bigint "pack_id", null: false
  t.datetime "updated_at", null: false
  t.bigint "user_id", null: false
  t.index ["custom_emoji_id"], name: "index_wxw_emoji_favorites_on_custom_emoji_id"
  t.index ["pack_id"], name: "index_wxw_emoji_favorites_on_pack_id"
  t.index ["user_id", "custom_emoji_id"], name: "index_wxw_emoji_favorites_on_user_id_and_custom_emoji_id", unique: true
end

create_table "wxw_emoji_reactions", force: :cascade do |t|
  t.bigint "pack_id", null: false
  t.bigint "custom_emoji_id"
  t.string "name"
  t.integer "position", null: false
  t.check_constraint "num_nonnulls(custom_emoji_id, name) = 1", name: "wxw_emoji_reaction_one_member"
  t.index ["pack_id", "position", "id"], name: "wxw_emoji_reactions_in_order"
  t.index ["custom_emoji_id", "pack_id"], name: "wxw_emoji_reactions_unique_custom", unique: true, where: "custom_emoji_id IS NOT NULL"
  t.index ["pack_id", "name"], name: "wxw_emoji_reactions_unique_native", unique: true, where: "name IS NOT NULL"
end

create_table "wxw_emoji_sections", force: :cascade do |t|
  t.datetime "created_at", null: false
  t.string "name", default: "", null: false
  t.integer "position", default: 0, null: false
  t.datetime "updated_at", null: false
end

create_table "wxw_emoji_translations", force: :cascade do |t|
  t.datetime "created_at", null: false
  t.string "language", null: false
  t.string "name", default: "", null: false
  t.bigint "translatable_id", null: false
  t.string "translatable_type", null: false
  t.datetime "updated_at", null: false
  t.index ["translatable_type", "translatable_id", "language"], name: "index_wxw_emoji_translations_on_owner_and_language", unique: true
end
add_foreign_key "wxw_emoji_packs", "users", on_delete: :cascade
add_foreign_key "wxw_emoji_packs", "wxw_emoji_sections", column: "section_id", on_delete: :restrict
add_foreign_key "wxw_emoji_packs", "custom_emojis", column: "featured_emoji_id", on_delete: :nullify
add_foreign_key "wxw_emoji_favorites", "wxw_emoji_packs", column: "pack_id", on_delete: :cascade
add_foreign_key "wxw_emoji_favorites", "custom_emojis", on_delete: :cascade
add_foreign_key "wxw_emoji_favorites", "users", on_delete: :cascade
add_foreign_key "wxw_emoji_reactions", "wxw_emoji_packs", column: "pack_id", on_delete: :cascade
add_foreign_key "wxw_emoji_reactions", "custom_emojis", on_delete: :cascade
