# frozen_string_literal: true

class Wxw::ReactionRecoveryWorker
  include Sidekiq::Worker
  include Redisable
  include Lockable
  include DomainControlHelper

  sidekiq_options queue: 'pull', retry: 8, lock: :until_executing, lock_ttl: 15.minutes.to_i

  def self.wake(uri)
    perform_async(uri) if uri.present? && Wxw::StatusReaction.exists?(pending_status_uri: uri)
  end

  def perform(uri)
    with_redis_lock("wxw_reaction_original:#{Digest::SHA256.hexdigest(uri)}") { recover(uri) }
  end

  private

  def recover(uri)
    pending = Wxw::StatusReaction.where(pending_status_uri: uri)
    last_id = pending.maximum(:id)
    return unless last_id

    batch = pending.where(id: ..last_id)
    if domain_not_allowed?(uri) || Tombstone.exists?(uri: uri)
      batch.update_all(retry_at: nil)
      return
    end

    status = Status.find_by(uri: uri)
    unless status
      return unless batch.exists?(retry_at: ..Time.current)

      status = fetch_original(uri, batch)
      return unless status
    end

    batch.update_all(retry_at: 1.day.from_now)
    service = Wxw::StatusReactionService.new
    batch.includes(:account).find_each do |row|
      next if row.account.unavailable? || domain_not_allowed?(row.account.domain)

      service.receive(row.account, status, row.activity_uri, row.payload['value'], row.payload['tag'], target_uri: uri)
    end
  end

  def fetch_original(uri, batch)
    batch.update_all(retry_at: 15.minutes.from_now)
    status = Wxw::ReactionOriginalService.new.call(uri, batch)
    batch.update_all(retry_at: 1.day.from_now) unless status
    status
  rescue Mastodon::UnexpectedResponseError => e
    raise unless [401, 403, 404, 410, 451].include?(e.response.code)

    batch.update_all(retry_at: e.response.code == 410 ? nil : 1.day.from_now)
    nil
  end
end
