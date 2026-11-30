# frozen_string_literal: true

require 'digest/sha1'

class Wxw::ReactionBroadcastWorker
  include Sidekiq::Worker

  CHANNEL = 'timeline:wxw:reactions'
  COUNT_PREFIX = 'wxw:reactions:counts:'
  INTERVAL = 10
  RETENTION = 10.minutes.to_i

  # Redis assigns the window so separate Rails processes agree on its boundary.
  MERGE = <<~LUA
    if ARGV[2] ~= '' then redis.call('PUBLISH', ARGV[2], ARGV[3]) end
    if #ARGV < 6 or redis.call('PUBSUB', 'NUMSUB', ARGV[1])[2] == 0 then return nil end
    local bucket = math.floor(redis.call('TIME')[1] / tonumber(ARGV[4]))
    local key = KEYS[1] .. bucket
    for i = 6, #ARGV, 4 do
      local field, count, stamp, emoji = ARGV[i], tonumber(ARGV[i+1]), ARGV[i+2], ARGV[i+3]
      local previous = redis.call('HGET', key, field)
      if not previous or tonumber(cjson.decode(previous)[2]) < tonumber(stamp) then
        redis.call('HSET', key, field, cjson.encode({count, stamp, emoji}))
      end
    end
    if redis.call('HSETNX', key, 'scheduled', '1') == 0 then return nil end
    redis.call('EXPIRE', key, tonumber(ARGV[5]))
    return bucket
  LUA

  # Usually a change is written and flushed in successive windows. Only a late
  # callback or worker needs to inspect intervening windows for a newer write.
  PUBLISH = <<~LUA
    local bucket, interval, retention = tonumber(ARGV[2]), tonumber(ARGV[3]), tonumber(ARGV[4])
    local last = math.floor(redis.call('TIME')[1] / interval) - 1
    local key = KEYS[1] .. bucket
    if redis.call('EXISTS', key) == 0 then return end
    local function superseded(field, stamp)
      local first = math.floor(stamp / (1000000 * interval))
      if first < last - retention / interval then return true end
      for i = math.min(first, bucket), last do
        if i ~= bucket then
          local value = redis.call('HGET', KEYS[1] .. i, field)
          if value then
            local other = tonumber(cjson.decode(value)[2])
            if other > stamp or (other == stamp and i > bucket) then return true end
          end
        end
      end
      return false
    end
    local posts = {}
    for _, post in ipairs(cjson.decode(ARGV[5])) do
      local id = post[1]
      if redis.call('HSETNX', key, 'sent:' .. id, '1') == 1 then
        local rows = {}
        for _, entry in ipairs(post[2].reactions) do
          local row, stamp = entry[1], tonumber(entry[2])
          if not superseded(id .. ':' .. row.name, stamp) then rows[#rows+1] = row end
        end
        if #rows > 0 then
          post[2].reactions = rows
          posts[#posts+1] = post
        end
      end
    end
    if #posts > 0 then redis.call('PUBLISH', ARGV[1], cjson.encode(posts)) end
  LUA

  MERGE_SHA = Digest::SHA1.hexdigest(MERGE)
  PUBLISH_SHA = Digest::SHA1.hexdigest(PUBLISH)

  def self.script(redis, source, sha, arguments)
    redis.call('EVALSHA', sha, 1, COUNT_PREFIX, *arguments)
  rescue Redis::CommandError => e
    raise unless e.message.include?('NOSCRIPT')

    redis.call('EVAL', source, 1, COUNT_PREFIX, *arguments)
  end

  def self.personal_confirmation(status_id, account_id, rows)
    names = rows.map(&:first)
    snapshot = Wxw::StatusReaction.snapshots([status_id], account_id, names: names)[status_id]
    return unless snapshot

    reactions = snapshot.fetch(:reactions)
    own = reactions.find { |row| row.delete(:me) }&.fetch(:name)
    missing = names.map { |name| Wxw::StatusReaction.public_name(name) } - reactions.pluck(:name)
    missing.each { |name| reactions << { name: name, count: 0 } }
    { status_id: status_id.to_s, name: own, reactions: reactions, seq: snapshot.fetch(:seq), legacy_favourite: snapshot[:legacy_favourite] }.compact
  end

  def self.notify(status_id, account, rows)
    local = account&.local?
    return if rows.empty? && !local

    personal = personal_confirmation(status_id, account.id, rows) if local
    args = [CHANNEL, personal ? "timeline:#{account.id}" : '', personal ? { event: 'wxw.reactions', payload: personal }.to_json : '', INTERVAL, RETENTION]
    rows.each do |name, _change, count, stamp, emoji_id|
      args.concat(["#{status_id}:#{Wxw::StatusReaction.public_name(name)}", count, stamp.to_s, emoji_id.to_s])
    end
    bucket = RedisConnection.with { |redis| script(redis, MERGE, MERGE_SHA, args) }
    perform_at(Time.at((bucket + 1) * INTERVAL), bucket) if bucket
  rescue Redis::BaseError, RedisClient::Error, ConnectionPool::TimeoutError => e
    Rails.logger.warn("Reaction stream notification for status #{status_id} failed: #{e.class}")
  end

  def perform(bucket)
    now, fields = RedisConnection.with do |redis|
      redis.multi do |tx|
        tx.time
        tx.hgetall("#{COUNT_PREFIX}#{bucket}")
      end
    end
    return if fields.empty?

    wait = (bucket + 1) * INTERVAL - now.first.to_i
    return self.class.perform_in(wait, bucket) if wait.positive?

    posts = Hash.new { |hash, id| hash[id] = [] }
    with_image = Hash.new { |hash, id| hash[id] = [] }
    fields.each do |field, value|
      id, _, name = field.partition(':')
      next if name.empty? || id == 'sent' || fields.key?("sent:#{id}")

      count, stamp, emoji = JSON.parse(value)
      row = { name: name, count: count }
      posts[id] << [row, stamp]
      with_image[emoji.to_i] << row if emoji.present?
    end
    Wxw::StatusReaction.assets_by_id(with_image.keys).each do |id, asset|
      with_image.fetch(id).each { |row| row.merge!(asset) }
    end
    posts.each_slice(100) do |group|
      changes = group.to_h
      batch = Wxw::StatusReactionCount.for_broadcast(changes).group_by(&:first).map do |id, counts|
        entries = changes.fetch(id.to_s)
        by_name = counts.to_h { |_id, _visibility, name, count, _seq| [name, count] }
        entries.each do |row, _stamp|
          row[:count] = by_name.fetch(row.fetch(:name))
          row.except!(:url, :static_url, :bytes, :match) if row[:count].zero?
        end
        post = [id.to_s, { reactions: entries, seq: counts.first.last }]
        post << 1 unless %w(public unlisted).include?(Status.visibilities.key(counts.first[1]))
        post
      end
      next if batch.empty?

      RedisConnection.with { |redis| self.class.script(redis, PUBLISH, PUBLISH_SHA, [CHANNEL, bucket, INTERVAL, RETENTION, batch.to_json]) }
    end
  end
end
