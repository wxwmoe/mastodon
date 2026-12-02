# frozen_string_literal: true

module Wxw::ProfileFormatParams
  private

  def account_params
    super.tap do |options|
      next unless params.key?(:content_type)

      content_type = params.permit(:content_type)[:content_type]
      raise Mastodon::ValidationError, 'Invalid profile format' unless Account.wxw_note_formats.value?(content_type)

      options[:wxw_content_type] = content_type
    end
  end
end
