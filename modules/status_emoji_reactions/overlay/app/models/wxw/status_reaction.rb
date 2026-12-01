# frozen_string_literal: true

class Wxw::StatusReaction < ApplicationRecord
  class << self
    include RoutingHelper
  end

  self.table_name = 'wxw_status_reactions'
  FIRST_VOTE = <<~SQL.squish.freeze
    SELECT r.id, r.reacted_at FROM wxw_status_reactions r
    WHERE r.status_id = c.status_id AND r.name = c.name AND r.favourite_id IS NOT NULL
    ORDER BY r.reacted_at, r.id LIMIT 1
  SQL

  belongs_to :account
  belongs_to :favourite, optional: true
  belongs_to :custom_emoji, optional: true

  def self.key(emoji)
    ":#{[emoji.shortcode, emoji.domain].compact.join('@')}:"
  end

  def self.native(value)
    Wxw::EmojiMembers.unicode(value)
  end

  def self.public_name(key)
    key&.delete_prefix(':')&.delete_suffix(':')
  end

  def self.storage_key(name)
    native(name) || (name.match?(/\A[\w+-]+(?:@.+)?\z/) ? ":#{name}:" : name)
  end

  def self.for_notifications(notifications)
    pairs = notifications.flat_map do |item|
      next [] unless item.type == :favourite && item.target_status

      actors = item.is_a?(NotificationGroup) ? item.sample_accounts.map(&:id) : [item.from_account_id]
      actors.map { |actor| [item.target_status.id, actor] }
    end.uniq
    return {} if pairs.empty?

    rows = Favourite.where([:status_id, :account_id] => pairs)
                    .joins('JOIN wxw_status_reactions r ON r.favourite_id = favourites.id AND r.name IS NOT NULL')
                    .pluck('favourites.status_id', 'favourites.account_id', 'r.name')
    assets = assets_for(rows.map { |_status_id, _account_id, key| public_name(key) })
    rows.each_with_object({}) do |(status_id, account_id, key), result|
      name = public_name(key)
      (result[status_id] ||= {})[account_id.to_s] = { name: name }.merge(assets.fetch(name, {}))
    end
  end

  def self.snapshots(ids, viewer_id = nil, names: nil)
    return {} if ids.empty?

    selected_names = 'AND c.name IN (:names, mine.name)' if names
    sql = sanitize_sql_array([<<~SQL, { viewer: viewer_id, ids: ids, names: names }])
      SELECT s.id, c.name, c.count,
             mine.name = c.name AS selected,
             f.id IS NOT NULL AND mine.name IS NULL AS legacy, #{Wxw::StatusReactionCount::SNAPSHOT_ORDER}
      FROM statuses s
      LEFT JOIN favourites f ON f.status_id = s.id AND f.account_id = :viewer
      LEFT JOIN wxw_status_reactions mine ON mine.favourite_id = f.id
      LEFT JOIN wxw_status_reaction_counts c ON c.status_id = s.id #{selected_names}
      LEFT JOIN LATERAL (#{FIRST_VOTE}) first_vote ON TRUE
      WHERE s.id IN (:ids)
      ORDER BY s.id, first_vote.reacted_at, first_vote.id
    SQL
    rows = with_connection { |connection| connection.select_rows(sql) }
    assets = assets_for(rows.filter_map { |row| public_name(row[1]) })
    rows.each_with_object({}) do |(id, name, count, selected, legacy, seq), result|
      snapshot = result[id] ||= { reactions: [], seq: seq }
      snapshot[:legacy_favourite] = true if legacy
      next unless name

      row = { name: public_name(name), count: count }
      image = assets[row[:name]]
      if image
        row[:url] = image.fetch(:url)
        row[:static_url] = image.fetch(:static_url)
        row[:bytes] = image[:bytes] if image.key?(:bytes)
      end
      row[:me] = true if selected
      row[:match] = true if image && image[:match]
      snapshot[:reactions] << row
    end
  end

  def self.for_fan_out(id, viewer_id, flags)
    return snapshots([id], viewer_id)[id] if flags['favourited']
    return { reactions: [], seq: flags.fetch('wxw_reaction_seq') } unless flags['wxw_counter_key']

    # Share counts and image lookups across recipients of the same original.
    Rails.cache.fetch("wxw/reaction-fan-out/v5/#{id}/#{flags.fetch('wxw_counter_key')}", expires_in: 1.minute) do
      snapshots([id])[id]
    end
  end

  def self.assets_for(names)
    custom = names.uniq.select { |name| name.include?('@') || CustomEmoji::SHORTCODE_ONLY_RE.match?(name) }
    return {} if custom.empty?

    remote, local = custom.partition { |name| name.include?('@') }
    images = remote_images(remote).merge(CustomEmoji.local.enabled.where(shortcode: local).index_by(&:shortcode))
    matches = local_matches(images.values)
    images.transform_values do |emoji|
      image = asset(emoji, blocked: false)
      image[:match] = true if matches.key?(emoji.id)
      image
    end
  end

  def self.remote_images(names)
    pairs = names.filter_map { |name| name.split('@', 2) if name.include?('@') }.uniq
    return {} if pairs.empty?

    enabled = Wxw::RemoteEmojiImage.on_account_servers(CustomEmoji.enabled.where([:shortcode, :domain] => pairs))
    origins = enabled.index_with { |emoji| media_domains(emoji) }
    variants = origins.values.flatten.uniq.index_with { |domain| DomainBlock.domain_variants(domain) }
    rules = DomainBlock.where(domain: variants.values.flatten.uniq).pluck(:domain, :reject_media).to_h
    blocked = variants.transform_values { |domains| rules[domains.find { |domain| rules.key?(domain) }] }
    enabled.reject { |emoji| origins.fetch(emoji).any? { |domain| blocked[domain] } }.index_by { |emoji| public_name(key(emoji)) }
  end

  def self.media_domains(emoji)
    return [] if emoji.local?

    [emoji.domain, Wxw::RemoteEmojiImage.object_host(emoji.uri)].compact.uniq
  end

  def self.local_matches(available)
    remote = available.select { |emoji| emoji.domain && emoji.image_file_size.to_i.positive? }
    return {} if remote.empty?

    local = CustomEmoji.listed.where(shortcode: remote.map(&:shortcode).uniq).index_by(&:shortcode)
    remote.each_with_object({}) do |emoji, matches|
      candidate = local[emoji.shortcode]
      matches[emoji.id] = candidate if candidate&.image_file_size == emoji.image_file_size
    end
  end

  def self.local_match_for(status, key)
    return unless Wxw::StatusReactionCount.exists?(status_id: status.id, name: key)

    name = public_name(key)
    remote = remote_images([name])[name]
    local_matches([remote])[remote.id] if remote
  end

  def self.merged_keys(status, key, bytes: nil)
    shortcode = key[/\A:([\w+-]+)(?:@[^@]+)?:\z/, 1]
    return [key] unless shortcode

    unless bytes.nil?
      bytes = Integer(bytes, 10, exception: false)
      raise Mastodon::ValidationError unless bytes&.positive?
    end

    pattern = ":#{sanitize_sql_like(shortcode)}@%:"
    keys = Wxw::StatusReactionCount.where(status_id: status.id).where('name LIKE ?', pattern).pluck(:name)
    return [key] if keys.empty? && !bytes

    remote = remote_images(keys.map { |name| public_name(name) })
    local = CustomEmoji.listed.find_by(shortcode: shortcode)
    unless bytes
      anchor = key.include?('@') ? remote[public_name(key)] : local
      return [key] unless anchor && anchor.image_file_size.to_i.positive?
      bytes = anchor.image_file_size
    end

    keys.select! { |name| remote[public_name(name)]&.image_file_size == bytes }
    keys << ":#{shortcode}:" if local&.image_file_size == bytes
    keys
  end

  def self.asset(emoji, blocked: emoji && media_domains(emoji).any? { |domain| DomainBlock.reject_media?(domain) })
    return {} if emoji.nil? || emoji.disabled? || blocked
    image = { url: full_asset_url(emoji.image.url), static_url: full_asset_url(emoji.image.url(:static)) }
    size = emoji.image_file_size
    image[:bytes] = size if size&.positive?
    image
  end

  attr_accessor :previous_key, :previous_emoji_id

  before_save :record_arrival, if: -> { will_save_change_to_favourite_id? && favourite_id }
  after_save :count_arrival, if: -> { saved_change_to_favourite_id? && favourite_id }

  def retire!
    update!(favourite: nil, status_id: nil, reacted_at: nil, name: nil, custom_emoji_id: nil,
            payload: nil, inboxes: [], expires_at: 7.days.from_now)
  end

  def self.prune_expired
    expired = where(expires_at: ..Time.current).order(:expires_at, :id)
    loop do
      removed = transaction do
        ids = expired.limit(500).lock('FOR UPDATE SKIP LOCKED').pluck(:id)
        where(id: ids).delete_all
      end
      break if removed < 500
    end
  end

  private

  def record_arrival
    self.status_id = favourite.status_id
    self.reacted_at = favourite.updated_at
    self.expires_at = nil
  end

  def count_arrival
    if previous_key != name || (account.local? && name.nil?)
      Wxw::StatusReactionCount.change(status_id, account, from: previous_key, to: name, emoji_id: custom_emoji_id, from_emoji_id: previous_emoji_id)
    end
  end
end
