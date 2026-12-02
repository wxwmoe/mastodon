# frozen_string_literal: true

module Wxw::RichTextProfile
  extend ActiveSupport::Concern

  included do
    class_attribute :wxw_note_formats, instance_writer: false, instance_predicate: false,
                                       default: Wxw::PostFormat::CONTENT_TYPES.slice('plain', 'markdown', 'html').freeze
    attribute :wxw_note_settings, :json
    validate :validate_wxw_note_settings, if: -> { local? && will_save_change_to_wxw_note_settings? }
    after_save :persist_wxw_note_settings, if: :saved_change_to_wxw_note_settings?
  end

  def wxw_content_type
    settings = wxw_note_settings
    format = settings['format'] if settings.is_a?(Hash)
    wxw_note_formats.fetch(format, local? ? 'text/plain' : 'text/html')
  end

  def wxw_content_type=(value)
    format = Wxw::PostFormat.stored_format(value, formats: wxw_note_formats)
    self.wxw_note_settings = format && { 'format' => format }
  end

  def wxw_note_settings
    return self[:wxw_note_settings] if attribute_came_from_user?('wxw_note_settings')

    wxw_account_setting&.settings&.fetch('bio', nil)
  end

  def wxw_note_settings=(value)
    return if wxw_note_settings == value

    wxw_note_settings_will_change!
    super
  end

  def wxw_note_formatter(federation: false)
    return unless local?

    content_type = wxw_content_type
    Wxw::HtmlFormatter.new(note, content_type: content_type) if %w(text/markdown text/html).include?(content_type)
  end

  private

  def validate_wxw_note_settings
    settings = wxw_note_settings
    errors.add(:note, :inclusion) unless settings.nil? || (settings.is_a?(Hash) && wxw_note_formats.key?(settings['format']))
  end

  def persist_wxw_note_settings
    Wxw::AccountSetting.write_key(id, 'bio', self[:wxw_note_settings])
    association(:wxw_account_setting).reset
  end
end
