# frozen_string_literal: true

module Wxw::IncomingReaction
  def perform
    status = status_from_uri(object_uri)
    uri = @json['id']
    return unless status && uri.is_a?(String) && uri.present? && uri.bytesize <= 2048
    return if delete_arrived_first?(uri)

    value = @json['_misskey_reaction'] || @json['content'] || @json['name']
    Wxw::StatusReactionService.new.receive(@account, status, uri, value, @json['tag'])
  end
end
