# frozen_string_literal: true

module Wxw::StatusFormatConcern
  def wxw_content_type
    return 'text/html' unless wxw_source_text?

    Wxw::PostFormat::CONTENT_TYPES.fetch(wxw_setting(:text_type), 'text/plain')
  end

  def wxw_source_text?
    local? || wxw_setting(:text_type) == 'mfm'
  end

  # Validation and serialization may submit identical HTML to the strict
  # sanitizer. Entity and quote markup can differ even for the same source.
  def wxw_sanitize_html(html)
    cached = @wxw_sanitized_html
    return cached.last if cached && cached.first == html

    result = Wxw::PostFormat.sanitize(html).freeze
    @wxw_sanitized_html = [html.dup.freeze, result]
    result
  end

  def wxw_content_type=(value)
    raise ArgumentError, 'Invalid content type' unless value.nil? || Wxw::PostFormat::CONTENT_TYPES.value?(value)

    wxw_write_setting(:text_type, value == 'text/plain' ? nil : Wxw::PostFormat::CONTENT_TYPES.key(value))
  end

  def wxw_content_type_changed?
    record = wxw_status_setting
    record.present? && (record.settings_in_database || {})['text_type'] != wxw_setting(:text_type)
  end
end
