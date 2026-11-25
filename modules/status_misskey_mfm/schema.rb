remove_check_constraint "wxw_status_settings", name: "wxw_status_settings_text_type"
add_check_constraint "wxw_status_settings", %q{NOT (settings ? 'text_type') OR settings->'text_type' IN ('"markdown"'::jsonb, '"html"'::jsonb, '"mfm"'::jsonb)}, name: "wxw_status_settings_text_type_mfm"
