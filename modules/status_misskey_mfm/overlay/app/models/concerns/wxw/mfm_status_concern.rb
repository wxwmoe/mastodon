# frozen_string_literal: true

module Wxw::MfmStatusConcern
  extend ActiveSupport::Concern

  included do
    validate :wxw_valid_mfm, if: -> { text.present? && local? && wxw_content_type == Wxw::MisskeyMfm::MIME }
  end

  def wxw_mfm_formatter(options = {})
    return unless wxw_content_type == Wxw::MisskeyMfm::MIME && text

    unless @wxw_parsed_source == text
      @wxw_mfm_nodes = Wxw::MisskeyMfm::Parser.new(text).parse
      @wxw_parsed_source = text.dup.freeze
    end
    owner = is_a?(StatusEdit) ? status.account : account
    options = options.merge(federated_emojis: emojis) if options[:federation]
    Wxw::MisskeyMfm::Formatter.new(text, options.merge(nodes: @wxw_mfm_nodes, domain: owner&.domain))
  rescue Wxw::MisskeyMfm::Parser::Limit
    nil
  end

  private

  def wxw_valid_mfm
    errors.add(:text, :wxw_mfm_complexity) unless wxw_mfm_formatter
  end
end
