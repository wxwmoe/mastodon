# frozen_string_literal: true

class Wxw::RemoteEmojiImage
  extend DomainControlHelper

  def self.direct?(account, uri)
    on_server?(account.domain, uri) { |origin| origin == normalized_origin(account.uri) }
  end

  # A Note can cache a borrowed tag under its author's domain. Only consult
  # actor origins for images that are hosted separately from that domain.
  def self.on_account_servers(emojis)
    direct, other = emojis.partition { |emoji| on_server?(emoji.domain, emoji.uri) }
    return direct if other.empty?

    authority = Arel.sql("split_part(uri, '/', 1) || '//' || split_part(uri, '/', 3)")
    origins = Account.where(domain: other.map(&:domain).uniq).distinct.pluck(:domain, authority)
                     .to_set { |domain, uri| [domain, normalized_origin(uri)] }
    direct + other.select { |emoji| on_server?(emoji.domain, emoji.uri) { |origin| origins.include?([emoji.domain, origin]) } }
  end

  def self.on_server?(domain, uri)
    return true if uri.blank?
    return false unless uri.is_a?(String)

    source = Addressable::URI.parse(uri)
    source.normalized_authority == domain || (block_given? && yield(source.origin))
  rescue Addressable::URI::InvalidURIError
    false
  end

  def self.normalized_origin(uri)
    Addressable::URI.parse(uri)&.origin
  rescue Addressable::URI::InvalidURIError
    nil
  end
  private_class_method :on_server?, :normalized_origin

  # An ID-less use may reuse an object from the account's own server.
  def self.object_uri(account, tag, emoji)
    tag&.dig('id').presence || (emoji.uri.presence if direct?(account, emoji.uri))
  end

  def self.object_host(uri)
    Addressable::URI.parse(uri).normalized_host if uri.present?
  rescue Addressable::URI::InvalidURIError
    nil
  end

  def self.blocked_source?(account, uri)
    host = object_host(uri)
    host && host != account.domain && (domain_not_allowed?(uri) || DomainBlock.reject_media?(host))
  end

  def self.from_tag(account, tag)
    return unless tag['name'].is_a?(String) && tag['icon'].is_a?(Hash)

    parser = ActivityPub::Parser::CustomEmojiParser.new(tag)
    return if parser.shortcode.blank? || !parser.image_remote_url.is_a?(String) || parser.image_remote_url.empty?
    return if parser.uri.present? && !parser.uri.is_a?(String)

    emoji = CustomEmoji.find_or_initialize_by(shortcode: parser.shortcode, domain: account.domain)
    # A Note may contain another server's tag. It cannot replace an existing object.
    return if emoji.persisted? && !direct?(account, parser.uri) && emoji.uri.presence != parser.uri
    return if blocked_source?(account, object_uri(account, tag, emoji))

    new(emoji, tag, parser.image_remote_url, account: account).store
  end

  def self.newer?(tag, emoji)
    return false unless tag&.dig('updated').is_a?(String) && tag['updated'].bytesize <= 64

    updated = ActivityPub::Parser::CustomEmojiParser.new(tag).updated_at
    updated && emoji.image_updated_at && updated > emoji.image_updated_at
  end

  def initialize(emoji, tag, url, account:)
    @emoji = emoji
    @tag = tag
    @url = url
    @uri = self.class.object_uri(account, tag, emoji)
  end

  def store
    old_uri = @emoji.uri.presence
    return if @emoji.disabled?
    return @emoji if old_uri == @uri && @emoji.image_file_name? && @url == @emoji.image_remote_url && !self.class.newer?(@tag, @emoji)

    # Fetch before locking, even for a different object at the same media URL.
    if @url == @emoji.image_remote_url
      @emoji.download_image!
    else
      @emoji.image_remote_url = @url
    end
    original = @emoji.image.queued_for_write[:original]
    return matching_image(scope.first) unless original

    scope.transaction(requires_new: true) do
      current = scope.lock.first
      next if current&.disabled?
      next matching_image(current) if current&.id != @emoji.id || current&.uri.presence != old_uri

      if current && current.image_file_name != @emoji.image_file_name_in_database
        next current if old_uri == @uri

        # The old object changed while its successor was downloading.
        original.rewind
        current.image = original
        current[:image_remote_url] = @url
        @emoji = current
      end

      @emoji.uri = @uri
      next @emoji if @emoji.save

      matching_image(@emoji.errors.of_kind?(:shortcode, :taken) ? scope.first : current)
    end
  rescue ActiveRecord::RecordNotUnique
    # Concurrent inserts for the same (shortcode, domain) share the winner.
    matching_image(scope.first)
  end

  private

  def matching_image(current)
    current if current && current.uri.presence == @uri
  end

  def scope
    CustomEmoji.where(shortcode: @emoji.shortcode, domain: @emoji.domain)
  end
end
