# frozen_string_literal: true

class Wxw::StatusReactionService < BaseService
  include Authorization
  include Payloadable

  def set(account, status, value = nil)
    status = status.proper
    authorize_with account, status, :favourite?
    account.with_lock('FOR NO KEY UPDATE') do
      favourite = Favourite.find_by(account: account, status: status)
      return favourite if favourite && value.nil? # Standard Mastodon favourite is idempotent.

      name, emoji = resolve_local(value, status) if value
      previous = favourite&.wxw_status_reaction
      return favourite if favourite && previous&.name == name

      previous_key = previous&.name
      previous_emoji_id = previous&.custom_emoji_id
      delivery_keys = []
      if favourite
        favourite.wxw_reaction_replaced = true
        delivery_keys.concat(deliver(favourite, previous, undo: true))
        favourite.destroy!
      end

      favourite = create_favourite(account, status)
      reaction = Wxw::StatusReaction.new(favourite: favourite, account: account, name: name, custom_emoji: emoji, inboxes: recipients(account, status),
                                         previous_key: previous_key, previous_emoji_id: previous_emoji_id)
      reaction.payload = like_payload(favourite, reaction)
      reaction.activity_uri = reaction.payload.fetch('id')
      reaction.save!
      delivery_keys.concat(deliver(favourite, reaction))
      Wxw::ReactionDelivery.wake_after_commit(delivery_keys)
      favourite
    end
  end

  def remove(account, status, expected: nil, expected_key: nil)
    account.with_lock('FOR NO KEY UPDATE') do
      favourite = Favourite.find_by(account: account, status: status.proper)
      return unless favourite
      reaction = favourite.wxw_status_reaction
      return if expected && expected != [favourite.id.to_s, reaction&.activity_uri]
      return if expected_key && expected_key != reaction&.name
      Wxw::ReactionDelivery.wake_after_commit(deliver(favourite, reaction, undo: true))
      favourite.destroy!
      favourite
    end
  end

  def receive(account, status, uri, value, tags, target_uri:)
    status = status&.proper
    if status.nil? || !can_receive?(account, status)
      remember(account, target_uri, uri, value, tags) if status.nil? || (!status.local? && !status.distributable?)
      return
    end

    row = Wxw::StatusReaction.find_by(account: account, activity_uri: uri)
    return if row && row.pending_status_uri != target_uri
    name, emoji = resolve_remote(account, value, tags)
    account.with_lock('FOR NO KEY UPDATE') do
      row = Wxw::StatusReaction.find_or_initialize_by(account: account, activity_uri: uri)
      return if row.persisted? && row.pending_status_uri != target_uri
      supersede_pending(account, target_uri) if row.new_record?
      favourite = Favourite.find_by(account: account, status: status)
      previous = favourite&.wxw_status_reaction
      previous_key = previous&.name
      previous_emoji_id = previous&.custom_emoji_id
      if favourite
        favourite.touch if previous_key != name
        previous&.retire!
      else
        favourite = create_favourite(account, status)
      end
      row.update!(favourite: favourite, name: name, custom_emoji: emoji, previous_key: previous_key, previous_emoji_id: previous_emoji_id,
                  pending_status_uri: nil, retry_at: nil, payload: nil)
    end
  end

  def undo(account, uri, status = nil)
    return unless uri.is_a?(String) && uri.present? && uri.bytesize <= 2048
    account.with_lock('FOR NO KEY UPDATE') do
      row = Wxw::StatusReaction.find_or_initialize_by(account: account, activity_uri: uri)
      if row.new_record?
        # Pre-upgrade favourites have no stored activity URI.
        legacy = Favourite.find_by(account: account, status: status.proper) if status
        legacy.destroy! if legacy && legacy.wxw_status_reaction.nil?
        row.update!(expires_at: 7.days.from_now)
      elsif row.pending_status_uri
        row.update!(pending_status_uri: nil, retry_at: nil, payload: nil, expires_at: 7.days.from_now)
      elsif row.favourite && (!status || row.favourite.status_id == status.proper.id)
        row.favourite.destroy!
      end
    end
  end

  private

  def can_receive?(account, status)
    federatable?(status) && StatusPolicy.new(account, status).favourite? &&
      (status.try(:wxw_remote_visibility).blank? || StatusPolicy.new(account, status, federation: true).favourite?)
  end

  def remember(account, target_uri, uri, value, tags)
    account.with_lock('FOR NO KEY UPDATE') do
      return if Wxw::StatusReaction.exists?(account: account, activity_uri: uri)

      supersede_pending(account, target_uri)
      value = nil unless value.is_a?(String) && value.bytesize <= 128
      payload = { 'value' => value }
      tag = remote_emoji_tag(tags, value.sub(/@\.:\z/, ':')) if value&.start_with?(':')
      payload['tag'] = tag if tag
      Wxw::StatusReaction.create!(account: account, activity_uri: uri, pending_status_uri: target_uri, payload: payload, retry_at: Time.current)
      ActiveRecord.after_all_transactions_commit { Wxw::ReactionRecoveryWorker.perform_async(target_uri) }
    end
  end

  def remote_emoji_tag(tags, name)
    tag = Array.wrap(tags).find { |item| item.is_a?(Hash) && item['type'] == 'Emoji' && item['name'] == name }
    return unless tag && tag['icon'].is_a?(Hash) && Wxw::ReactionOriginalService.valid_target?(tag['icon']['url'])

    result = { 'type' => 'Emoji', 'name' => name, 'icon' => tag['icon'].slice('url') }
    result['id'] = tag['id'] if Wxw::ReactionOriginalService.valid_target?(tag['id'])
    result
  end

  def supersede_pending(account, target_uri)
    Wxw::StatusReaction.where(account: account, pending_status_uri: target_uri).update_all(pending_status_uri: nil, retry_at: nil, payload: nil, expires_at: 7.days.from_now)
  end

  def create_favourite(account, status)
    favourite = Favourite.create!(account: account, status: status)
    ActiveRecord.after_all_transactions_commit do
      LocalNotificationWorker.perform_async(status.account_id, favourite.id, 'Favourite', 'favourite') if status.account.local?
      Trends.statuses.register(status)
      ActivityTracker.increment('activity:interactions') if account.local?
    end
    favourite
  end

  def resolve_local(value, status)
    native = Wxw::StatusReaction.native(value)
    return [native, nil] if native
    return [value, nil] if federated_unicode?(value) && status.favourites.joins(:wxw_status_reaction).exists?(wxw_status_reactions: { name: value })
    if value.match?(/\A:[\w+-]+:\z/)
      emoji = CustomEmoji.listed.find_by(shortcode: value[1...-1])
    elsif value.start_with?(':') && value.include?('@')
      emoji = Wxw::StatusReaction.local_match_for(status, value)
    end
    return [Wxw::StatusReaction.key(emoji), emoji] if emoji

    raise Mastodon::ValidationError, I18n.t('reactions.errors.unrecognized_emoji')
  end

  def resolve_remote(account, value, tags)
    return [nil, nil] unless value.is_a?(String)
    native = Wxw::StatusReaction.native(value)
    return [native, nil] if native
    match = /\A:([\w+-]{1,64})(?:@\.)?:\z/.match(value)
    unless match
      # A peer may already support a newer Unicode sequence than our picker.
      return [value, nil] if federated_unicode?(value)
      return [nil, nil]
    end

    code = match[1]
    name = ":#{code}@#{account.domain}:"
    return [nil, nil] if DomainBlock.reject_media?(account.domain)
    emoji = CustomEmoji.find_by(shortcode: code, domain: account.domain)
    return [nil, nil] if emoji&.disabled?

    tag = remote_emoji_tag(tags, ":#{code}:")
    parser = ActivityPub::Parser::CustomEmojiParser.new(tag) if tag
    url = parser&.image_remote_url || emoji&.image_remote_url
    if url.present? && (!emoji&.image_file_name? || emoji.image_remote_url != url)
      emoji ||= CustomEmoji.new(shortcode: code, domain: account.domain, uri: parser&.uri)
      emoji.image_remote_url = url
      # Keep a cached original, including one saved concurrently by another Like.
      emoji = CustomEmoji.find_by(shortcode: code, domain: account.domain) unless save_remote_emoji(emoji)
    end
    return [nil, nil] unless emoji&.image_file_name? && !emoji.disabled?

    [name, emoji]
  end

  def save_remote_emoji(emoji)
    CustomEmoji.transaction(requires_new: true) { emoji.save }
  rescue ActiveRecord::RecordNotUnique
    false
  end

  def federated_unicode?(value)
    value.bytesize <= 128 && value.grapheme_clusters.one? && value.match?(/[\p{Extended_Pictographic}\p{Regional_Indicator}]/)
  end

  def federatable?(status)
    !status.respond_to?(:wxw_federatable?) || status.wxw_federatable?
  end

  def recipients(account, status)
    return [] unless federatable?(status)
    inboxes = []
    inboxes << status.account.inbox_url if status.account.activitypub? && !status.account.local?
    visibility = status.try(:wxw_effective_remote_visibility) || status.visibility
    followers = account.followers.remote.without_suspended
    if %w(public unlisted).include?(visibility) && status.distributable?
      inboxes.concat(followers.not_excluded_by_account(status.account).inboxes)
    elsif status.account.local?
      allowed = status.mentions.select(:account_id)
      followers = followers.where(id: allowed).or(followers.where(id: status.account.followers.select(:id))) if visibility == 'private'
      followers = followers.where(id: allowed) unless visibility == 'private'
      inboxes.concat(followers.pluck(:inbox_url))
    end
    inboxes.compact_blank.uniq
  end

  def like_payload(favourite, reaction)
    like = serialize_payload(favourite, ActivityPub::LikeSerializer).deep_stringify_keys
    if reaction
      like['id'] = reaction.activity_uri if reaction.activity_uri
      if reaction.custom_emoji&.local?
        tag = serialize_payload(reaction.custom_emoji, ActivityPub::EmojiSerializer).deep_stringify_keys
        like['@context'] = (Array.wrap(like['@context']) + Array.wrap(tag.delete('@context'))).uniq
        like['tag'] = [tag]
      end
      if reaction.name.present? && (!reaction.name.start_with?(':') || reaction.custom_emoji&.local?)
        like['@context'] = Array.wrap(like['@context']) + [{ '_misskey_reaction' => 'https://misskey-hub.net/ns#_misskey_reaction' }]
        like['content'] = like['_misskey_reaction'] = reaction.name
      end
    end
    like
  end

  def deliver(favourite, reaction, undo: false)
    inboxes = reaction ? reaction.inboxes : [favourite.status.account.inbox_url].compact_blank
    return [] if inboxes.empty? || (!reaction && favourite.status.account.local?)

    like = reaction&.payload || like_payload(favourite, reaction)
    payload = if undo
                { '@context' => like['@context'], 'id' => "#{like['id']}/undo", 'type' => 'Undo', 'actor' => like['actor'], 'object' => like.except('@context') }
              else
                like
              end
    Wxw::ReactionDelivery.enqueue(favourite.account_id, inboxes, payload)
  end
end
