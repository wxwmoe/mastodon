# frozen_string_literal: true

module Wxw::IncomingReaction
  include DomainControlHelper

  def perform
    uri = @json['id']
    return unless uri.is_a?(String) && uri.present? && uri.bytesize <= 2048
    return if delete_arrived_first?(uri)

    target = reaction_target
    return unless Wxw::ReactionOriginalService.valid_target?(target)

    status = status_from_uri(target)
    return if !status && (ActivityPub::TagManager.instance.local_uri?(target) || domain_not_allowed?(target))

    value = @json['_misskey_reaction'] || @json['content'] || @json['name']
    Wxw::StatusReactionService.new.receive(@account, status, uri, value, @json['tag'], target_uri: target)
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
