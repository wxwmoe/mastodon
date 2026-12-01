# frozen_string_literal: true

class Wxw::StatusReactionCount < ApplicationRecord
  self.table_name = 'wxw_status_reaction_counts'
  self.primary_key = [:status_id, :name]

  # Completed top-level transactions form a monotonically growing set. Its size
  # orders two committed reads, including commits with older transaction IDs.
  # The scalar subquery is evaluated once for the whole batch.
  SNAPSHOT_ORDER = <<~SQL.squish.freeze
    (SELECT (pg_snapshot_xmax(s)::text::bigint - (SELECT count(*) FROM pg_snapshot_xip(s)))::text
     FROM pg_current_snapshot() s)
  SQL

  # A changed shortcode may now group differently after artwork or availability
  # changed. Refresh its active sources on this post with the same snapshot.
  def self.for_broadcast(changes)
    pairs = changes.flat_map do |id, entries|
      entries.map do |name, stamp|
        key = Wxw::StatusReaction.storage_key(name)
        { id: id, key: key, stamp: stamp, shortcode: (name.partition('@').first if key.start_with?(':')) }
      end
    end
    statuses = Status.without_reblogs.joins(:account).merge(Account.without_suspended).select(:id, :visibility).reorder(nil)
    sql = sanitize_sql_array([<<~SQL, pairs.to_json])
      WITH changed AS (
        SELECT * FROM jsonb_to_recordset(?::jsonb) AS p(id bigint, key text, stamp bigint, shortcode text)
      ), shortcodes AS (
        SELECT id, shortcode, MAX(stamp) AS stamp FROM changed p
        WHERE shortcode IS NOT NULL
        GROUP BY id, shortcode
      ), requested AS (
        SELECT id, key, stamp FROM changed
        UNION ALL
        SELECT c.status_id, c.name, u.stamp FROM shortcodes u
        JOIN wxw_status_reaction_counts c ON c.status_id = u.id
          AND (c.name = ':' || u.shortcode || ':' OR starts_with(c.name, ':' || u.shortcode || '@'))
        WHERE NOT EXISTS (SELECT 1 FROM changed p WHERE p.id = c.status_id AND p.key = c.name)
      )
      SELECT s.id, s.visibility, trim(both ':' from p.key) AS name, COALESCE(c.count, 0),
             p.stamp::text, #{SNAPSHOT_ORDER}
      FROM requested p
      JOIN (#{statuses.to_sql}) s ON s.id = p.id
      LEFT JOIN wxw_status_reaction_counts c ON c.status_id = s.id AND c.name = p.key
    SQL
    with_connection { |connection| connection.select_rows(sql) }
  end

  def self.lock_for_purge(favourites)
    sql = <<~SQL
      SELECT c.status_id FROM wxw_status_reaction_counts c
      JOIN wxw_status_reactions r ON r.status_id = c.status_id AND r.name = c.name
      WHERE r.favourite_id IN (#{favourites.reorder(nil).select(:id).to_sql})
      ORDER BY c.status_id, c.name COLLATE "C" FOR UPDATE OF c
    SQL
    with_connection { |connection| connection.select_rows(sql) }
  end

  def self.change(status_id, account, from: nil, to: nil, emoji_id: nil, from_emoji_id: nil)
    rows = []
    if from != to
      moves = [[from, -1], [to, 1]].select(&:first)
      sql = sanitize_sql_array([<<~SQL, *moves.flatten, status_id])
        WITH moves(name, amount) AS MATERIALIZED (
          SELECT name, amount FROM (VALUES #{moves.map { '(?::text, ?::integer)' }.join(', ')}) AS v(name, amount)
          ORDER BY name COLLATE "C"
        )
        SELECT name, amount, wxw_adjust_reaction_count(?, name, amount) AS count,
               (EXTRACT(EPOCH FROM clock_timestamp()) * 1000000)::bigint AS stamp FROM moves
      SQL
      rows = with_connection { |connection| connection.select_rows(sql) }
      rows.each { |row| row << (row[0] == to ? emoji_id : from_emoji_id) }
    end
    ActiveRecord.after_all_transactions_commit { Wxw::ReactionBroadcastWorker.notify(status_id, account, rows) }
  end

  def self.refresh_image!(status_id, name, image_id)
    # Keep the count and advance its xmin, which also keys the fan-out cache.
    sql = sanitize_sql_array([<<~SQL, status_id, name])
      UPDATE wxw_status_reaction_counts SET count = count WHERE status_id = ? AND name = ?
      RETURNING count, (EXTRACT(EPOCH FROM clock_timestamp()) * 1000000)::bigint
    SQL
    count, stamp = with_connection { |c| c.select_rows(sql) }.first
    return unless count

    ActiveRecord.after_all_transactions_commit { Wxw::ReactionBroadcastWorker.notify(status_id, nil, [[name, 0, count, stamp, image_id]]) }
  end
end
