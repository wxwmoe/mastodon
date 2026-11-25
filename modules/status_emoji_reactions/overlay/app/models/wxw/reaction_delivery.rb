# frozen_string_literal: true

class Wxw::ReactionDelivery < ApplicationRecord
  self.table_name = 'wxw_status_reaction_deliveries'

  MAX_ATTEMPTS = 17

  belongs_to :account

  def attempts_exhausted?
    attempts.to_i >= MAX_ATTEMPTS
  end

  class << self
    # The caller holds the reacting account's transaction across a replacement.
    def enqueue(account_id, inboxes, payload)
      inboxes.uniq.each_slice(500).flat_map do |destinations|
        if payload.fetch('type') == 'Undo'
          destinations -= cancel_unattempted_likes(account_id, destinations, payload.fetch('object').fetch('id'))
        end
        next [] if destinations.empty?

        rows = destinations.map { |inbox| { account_id: account_id, inbox: inbox, payload: payload, attempts: 0 } }
        insert_all!(rows, returning: %w(ordering_key)).rows.flatten
      end
    end

    def wake_after_commit(keys)
      return if keys.empty?

      ActiveRecord.after_all_transactions_commit { Wxw::ReactionDeliveryWorker.push_bulk(keys.uniq, limit: 1_000) { |key| [key] } }
    end

    def claim(key)
      transaction do
        loop do
          head = where(ordering_key: key).order(:id).lock.first
          break unless head && head.available_at <= Time.current

          if head.attempts_exhausted?
            head.delete
            next
          end

          # A timeout or a crash can occur after the peer has already received the Like.
          head.update!(attempts: head.attempts.to_i + 1, available_at: 5.minutes.from_now)
          break head
        end
      end
    end

    def overdue_keys
      now = Time.current
      overdue = where(available_at: ..(now - 5.minutes))
      expired_final = where(available_at: ..now, attempts: MAX_ATTEMPTS..)
      overdue.or(expired_final).where(<<~SQL.squish).order(:available_at, :id).limit(500).pluck(:ordering_key)
        NOT EXISTS (
          SELECT 1 FROM #{quoted_table_name} older
          WHERE older.ordering_key = #{quoted_table_name}.ordering_key
            AND older.id < #{quoted_table_name}.id
        )
      SQL
    end

    private

    def cancel_unattempted_likes(account_id, inboxes, like_id)
      # DELETE rechecks the predicate after a concurrent claim. Only its returned
      # inboxes can omit the Undo, even when other recipients have the same Like.
      sql = sanitize_sql_array([<<~SQL.squish, account_id, inboxes, like_id])
        DELETE FROM #{quoted_table_name}
        WHERE account_id = ? AND inbox IN (?) AND attempts = 0
          AND payload->>'type' = 'Like' AND payload->>'id' = ?
        RETURNING inbox
      SQL
      with_connection { |connection| connection.exec_query(sql).rows.flatten }
    end
  end
end
