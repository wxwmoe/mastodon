# frozen_string_literal: true

module Wxw::RichTextActorSerializer
  extend ActiveSupport::Concern

  included do
    context_extensions :misskey_summary
    attribute :wxw_misskey_summary, key: :_misskey_summary, if: :wxw_misskey_summary?
  end

  def wxw_misskey_summary?
    object.local? && !object.unavailable? && object.note.present? && wxw_misskey_summary.present?
  end

  def wxw_misskey_summary
    return unless object.wxw_content_type == 'text/markdown'
    return @wxw_misskey_summary if defined?(@wxw_misskey_summary)

    @wxw_misskey_summary = Wxw::MfmFormatter.new(summary, emojis: object.emojis).to_s
  end
end
