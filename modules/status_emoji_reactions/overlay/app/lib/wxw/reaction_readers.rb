# frozen_string_literal: true

class Wxw::ReactionReaders < ActiveSupport::CurrentAttributes
  attribute :reads

  TTL = 1.hour.to_i

  RENEW = <<~LUA
    local now = tonumber(redis.call('TIME')[1])
    local ttl = tonumber(ARGV[2])
    for _, key in ipairs(KEYS) do
      redis.call('ZADD', key, now + ttl, ARGV[1])
      redis.call('EXPIRE', key, ttl)
      redis.call('ZREMRANGEBYSCORE', key, '-inf', now)
    end
    return #KEYS
  LUA

  # A presenter may preload a quoted post that its serializer subsequently hides.
  # Collect only the restricted originals that actually supplied a summary.
  def self.observe(status, viewer_id)
    return if status.distributable? || !viewer_id

    self.reads ||= {}
    (reads[viewer_id] ||= Set.new) << status.id
  end

  def self.flush
    return if reads.blank?

    viewer_id = yield
    ids = reads.delete(viewer_id)
    return if ids.blank?

    keys = ids.map { |id| "wxw:reactions:readers:#{id}" }
    RedisConnection.with { |redis| redis.eval(RENEW, keys: keys, argv: [viewer_id.to_s, TTL]) }
  rescue Redis::BaseError, RedisClient::Error, ConnectionPool::TimeoutError => e
    Rails.logger.warn("Storing reaction readers failed: #{e.class}")
  end
end
