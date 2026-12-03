# frozen_string_literal: true

module Wxw::StatusFormatSettingConcern
  extend ActiveSupport::Concern

  TEXT_TYPES = (Wxw::PostFormat::CONTENT_TYPES.keys - ['plain']).freeze

  included do
    self.supported_setting_keys += %w(text_type)
    self.allowed_remote_settings += [{ 'text_type' => 'markdown' }, { 'text_type' => 'mfm' }]
    validate :supported_text_type
  end

  private

  def supported_text_type
    return unless settings.is_a?(Hash) && settings.key?('text_type')

    type = settings['text_type']
    return if TEXT_TYPES.include?(type)
    # Preserve stored MFM and its snapshots when the renderer is disabled.
    return if type == 'mfm' && (status_edit.present? || settings_in_database&.fetch('text_type', nil) == type)

    errors.add(:settings, :invalid)
  end
end
