# frozen_string_literal: true

module Wxw::StatusFormatConcern
  def wxw_content_type
    return 'text/html' unless wxw_source_text?

    Wxw::PostFormat::CONTENT_TYPES.fetch(wxw_setting(:text_type), 'text/plain')
  end

  def wxw_source_text?
    local? || %w(markdown mfm).include?(wxw_setting(:text_type))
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
    wxw_write_setting(:text_type, Wxw::PostFormat.stored_format(value))
  end

  def wxw_content_type_changed?
    record = wxw_status_setting
    record.present? && (record.settings_in_database || {})['text_type'] != wxw_setting(:text_type)
  end
end
