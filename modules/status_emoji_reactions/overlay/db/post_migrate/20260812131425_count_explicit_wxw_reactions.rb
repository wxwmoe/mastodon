# frozen_string_literal: true

class CountExplicitWxwReactions < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    index = :index_wxw_reactions_on_named_arrival
    columns = [:status_id, :name, :reacted_at, :id]
    unless index_exists?(:wxw_status_reactions, columns, name: index, valid: true)
      remove_index :wxw_status_reactions, name: index, algorithm: :concurrently, if_exists: true
      # FIRST_VOTE matches the first two columns, then reads the first (reacted_at, id) in order.
      safety_assured do
        add_index :wxw_status_reactions, columns, name: index, where: 'favourite_id IS NOT NULL AND name IS NOT NULL', algorithm: :concurrently
      end
    end

    safety_assured do
      with_reaction_write_lock do
        # Both schema:load and the original create migration install the current
        # SQL on fresh databases. Only a deployed copy can still fold NULL into ❤.
        legacy_function = select_value(<<~SQL)
          SELECT strpos(prosrc, 'COALESCE(OLD.name') > 0 FROM pg_proc
          WHERE oid = 'wxw_retire_deleted_reaction()'::regprocedure
        SQL
        execute Rails.root.join('db/wxw_status_reaction_counts.sql').read if legacy_function
        execute "UPDATE wxw_status_reactions SET name = '❤️' WHERE favourite_id IS NOT NULL AND name = '❤'"
        # Active inbound Likes no longer retain their tag. Reuse any matching
        # cached artwork, preserving the Favourite and activity URI in both cases.
        execute <<~SQL
          WITH missing AS (
            SELECT r.id, e.id AS emoji_id
            FROM wxw_status_reactions r
            LEFT JOIN custom_emojis attached ON attached.id = r.custom_emoji_id
            LEFT JOIN custom_emojis e ON e.shortcode = split_part(trim(both ':' from r.name), '@', 1)
              AND e.domain = split_part(trim(both ':' from r.name), '@', 2) AND e.image_file_name <> '' AND NOT e.disabled
            WHERE r.favourite_id IS NOT NULL AND r.name LIKE ':%@%:' AND NULLIF(attached.image_file_name, '') IS NULL
          )
          UPDATE wxw_status_reactions r
          SET custom_emoji_id = m.emoji_id, name = CASE WHEN m.emoji_id IS NOT NULL THEN r.name END
          FROM missing m WHERE r.id = m.id
        SQL
        execute <<~SQL
          WITH totals AS MATERIALIZED (
            SELECT status_id, name, COUNT(*) AS count FROM wxw_status_reactions
            WHERE favourite_id IS NOT NULL AND name IS NOT NULL GROUP BY status_id, name
          ), removed AS (
            DELETE FROM wxw_status_reaction_counts c
            WHERE NOT EXISTS (SELECT 1 FROM totals t WHERE (t.status_id, t.name) = (c.status_id, c.name))
          )
          INSERT INTO wxw_status_reaction_counts AS c (status_id, name, count)
          SELECT status_id, name, count FROM totals
          ON CONFLICT (status_id, name) DO UPDATE SET count = EXCLUDED.count WHERE c.count <> EXCLUDED.count
        SQL
      end
    end
    remove_index :wxw_status_reactions, name: :index_wxw_reactions_on_status_name_arrival, algorithm: :concurrently, if_exists: true
  end

  def down
    raise ActiveRecord::IrreversibleMigration, 'Unresolvable remote shortcodes were converted to ordinary favourites'
  end

  private

  def with_reaction_write_lock
    # A native purge may already hold counter row locks before it clears the
    # corresponding reactions. Release both table locks if either is busy.
    30.times do |attempt|
      return transaction do
        execute 'LOCK TABLE wxw_status_reactions, wxw_status_reaction_counts IN EXCLUSIVE MODE NOWAIT'
        yield
      end
    rescue ActiveRecord::LockWaitTimeout
      raise if attempt == 29

      sleep 1
    end
  end
end
