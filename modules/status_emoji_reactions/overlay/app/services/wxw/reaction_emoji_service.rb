# frozen_string_literal: true

class Wxw::ReactionEmojiService < BaseService
  include JsonLdHelper

  def self.tag_for(tags, name)
    names = [name, name.delete_prefix(':').delete_suffix(':')]
    tag = Array.wrap(tags).find { |item| item.is_a?(Hash) && item['type'] == 'Emoji' && names.include?(item['name']) }
    return unless tag
    return if tag['id'].present? && !Wxw::ReactionOriginalService.valid_target?(tag['id'])

    result = { 'type' => 'Emoji', 'name' => name }
    result['id'] = tag['id'] if tag['id'].present?
    result['updated'] = tag['updated'] if tag['updated'].is_a?(String) && tag['updated'].bytesize <= 64
    result['icon'] = tag['icon'].slice('url') if tag['icon'].is_a?(Hash) && Wxw::ReactionOriginalService.valid_target?(tag['icon']['url'])
    result if result.key?('id') || result.key?('icon')
  end

  def call(account, shortcode, tags)
    return if DomainBlock.reject_media?(account.domain)

    tag = self.class.tag_for(tags, ":#{shortcode}:")
    uri = tag&.dig('id')
    return local_emoji(shortcode, uri) if ActivityPub::TagManager.instance.local_uri?(uri)

    direct = Wxw::RemoteEmojiImage.direct?(account, uri)
    # A direct use belongs to the account domain. A third-party use belongs
    # to the Emoji object's server, independently of any WebFinger aliases.
    domain = direct ? account.domain : Addressable::URI.parse(uri).normalized_authority
    emoji = CustomEmoji.find_or_initialize_by(shortcode: shortcode, domain: domain)
    return if emoji.disabled?

    uri = Wxw::RemoteEmojiImage.object_uri(account, tag, emoji)
    return if Wxw::RemoteEmojiImage.blocked_source?(account, uri)

    if direct
      return if uri.nil? && emoji.uri.present? && !tag&.dig('icon', 'url')
    else
      return emoji if emoji.uri == uri && emoji.image_file_name? && !Wxw::RemoteEmojiImage.newer?(tag, emoji)
      tag = verified_tag(uri, shortcode)
      unless tag
        return emoji if emoji.uri == uri && emoji.image_file_name?
        return
      end
    end

    url = tag&.dig('icon', 'url')
    return emoji if url.blank? && emoji.image_file_name? && (uri.blank? || emoji.uri == uri)
    url ||= emoji.image_remote_url if uri.blank? || emoji.uri == uri
    return if url.blank?

    image = Wxw::RemoteEmojiImage.new(emoji, tag, url, account: account).store
    image if image&.image_file_name? && !image.disabled? && (uri.blank? || image.uri == uri)
  end

  private

  def local_emoji(shortcode, uri)
    emoji = CustomEmoji.local.enabled.find_by(shortcode: shortcode)
    emoji if emoji&.image_file_name? && ActivityPub::TagManager.instance.uri_for(emoji) == uri
  end

  def verified_tag(uri, shortcode)
    document = fetch_resource_without_id_validation(uri, allow_redirects: false)
    return unless document.is_a?(Hash) && document['id'] == uri && supported_context?(document)

    self.class.tag_for(document, ":#{shortcode}:")
  rescue Mastodon::HostValidationError, Mastodon::LengthValidationError, *Mastodon::HTTP_CONNECTION_ERRORS
    nil
  end
end
