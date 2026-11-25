# frozen_string_literal: true

module Wxw::PostFormatPreference
  extend ActiveSupport::Concern

  included do
    setting :wxw_default_post_format, default: 'plain', in: Wxw::PostFormat::CONTENT_TYPES.keys
    setting :wxw_default_api_post_format, default: 'plain', in: Wxw::PostFormat::CONTENT_TYPES.keys
  end
end
