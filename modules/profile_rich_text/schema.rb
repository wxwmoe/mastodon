add_check_constraint "wxw_account_settings", <<~SQL.squish, name: "wxw_account_settings_bio"
  NOT (settings ? 'bio') OR (
    jsonb_typeof(settings->'bio') = 'object'
    AND jsonb_typeof(settings->'bio'->'format') = 'string'
    AND settings->'bio'->>'format' <> ''
  ) IS TRUE
SQL
