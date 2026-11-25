# frozen_string_literal: true

class Wxw::ReactionOriginalService < BaseService
  include JsonLdHelper
  include DomainControlHelper

  def self.valid_target?(uri)
    return false unless uri.is_a?(String) && uri.bytesize <= 2048

    parsed = Addressable::URI.parse(uri)
    %w(http https).include?(parsed.scheme) && parsed.normalized_host.present? && parsed.userinfo.nil?
  rescue Addressable::URI::InvalidURIError
    false
  end

  def call(uri, pending)
    return if !self.class.valid_target?(uri) || ActivityPub::TagManager.instance.local_uri?(uri) || domain_not_allowed?(uri)

    # Mastodon's canonical status URI identifies a possible signer even when
    # the author requires an authenticated GET. Verify attribution on the reply.
    actor_uri = uri[%r{\A(.+)/statuses/[0-9]+\z}, 1]
    author = Account.remote.without_suspended.find_by(uri: actor_uri) if actor_uri
    reader = author&.followers&.local&.without_suspended&.first
    return unless reader || locally_followed_reactor?(pending)

    document, attribution = fetch_note(uri, reader, expected_author: author&.uri)
    return unless document

    author = Account.remote.without_suspended.find_by(uri: attribution) unless author&.uri == attribution
    visibility = visibility_of(document, author)
    if visibility == :private && !reader && author
      reader = author.followers.local.without_suspended.first
      return unless reader

      document, = fetch_note(uri, reader, expected_author: attribution)
      return unless document

      visibility = visibility_of(document, author)
    end
    return unless %i(public unlisted).include?(visibility) || (visibility == :private && confirmed_reader?(author, reader))

    ActivityPub::FetchRemoteStatusService.new.call(uri, prefetched_body: document, expected_actor_uri: attribution)
  end

  private

  def fetch_note(uri, reader, expected_author:)
    document = fetch_resource_without_id_validation(uri, allow_redirects: false, on_behalf_of: reader, raise_on_error: :all)
    return unless document.is_a?(Hash) && document['id'] == uri
    return unless supported_context?(document) && equals_or_includes_any?(document['type'], ActivityPub::Activity::SUPPORTED_TYPES + ActivityPub::Activity::CONVERTED_TYPES)

    actor = first_of_value(document['attributedTo'])
    actor = actor['id'] if actor.is_a?(Hash)
    return unless self.class.valid_target?(actor) && Addressable::URI.parse(actor).origin == Addressable::URI.parse(uri).origin
    return if expected_author && expected_author != actor

    [document, actor]
  end

  def visibility_of(document, author)
    ActivityPub::Parser::StatusParser.new(document, object: document, followers_collection: author&.followers_url.presence).visibility
  end

  def confirmed_reader?(author, reader)
    reader && author&.followers_url.present? && author.followers.local.without_suspended.exists?(reader.id)
  end

  def locally_followed_reactor?(pending)
    followed = Follow.where(account_id: Account.local.without_suspended.select(:id)).select(:target_account_id)
    pending.exists?(account_id: Account.without_suspended.where(id: followed).select(:id))
  end
end
