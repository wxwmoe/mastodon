# frozen_string_literal: true

module Wxw::IncomingReaction
  include DomainControlHelper

  def perform
    content = @json['content'].presence
    return if @json['type'] != 'Like' && !content.is_a?(String)

    uri = @json['id']
    return unless uri.is_a?(String) && uri.present? && uri.bytesize <= 2048
    # Avoid fetching artwork for an already withdrawn vote. All writes check under the account lock.
    return if content.is_a?(String) && content.start_with?(':') && delete_arrived_first?(uri)

    target = reaction_target
    return unless Wxw::ReactionOriginalService.valid_target?(target)

    status = status_from_uri(target)
    return if !status && (ActivityPub::TagManager.instance.local_uri?(target) || domain_not_allowed?(target))

    Wxw::StatusReactionService.new.receive(@account, status, uri, content, @json['tag'], target_uri: target)
  end

  private

  def reaction_target
    target = @object.is_a?(Hash) ? @object['id'] : @object
    return target unless target.is_a?(String) && target.start_with?('bear:')

    Addressable::URI.parse(target).query_values&.fetch('u', nil)
  rescue Addressable::URI::InvalidURIError
    nil
  end
end
