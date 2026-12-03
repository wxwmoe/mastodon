# frozen_string_literal: true

module Wxw::MfmProfile
  extend ActiveSupport::Concern

  included do
    self.wxw_note_formats = Wxw::PostFormat::CONTENT_TYPES.slice('plain', 'mfm', 'markdown', 'html').freeze
    validate :validate_mfm_note, if: -> { local? && wxw_content_type == Wxw::MisskeyMfm::MIME && (will_save_change_to_note? || will_save_change_to_wxw_note_settings?) }
    validate :validate_federated_display_name, if: -> { local? && will_save_change_to_display_name? }
  end

  def wxw_import_mfm_note(summary, source, only_key:)
    # A key refresh may omit both parts of an existing MFM biography.
    return if only_key && wxw_content_type == Wxw::MisskeyMfm::MIME

    self.note = (summary || '')[0...Account::NOTE_LENGTH_HARD_LIMIT]
    return if only_key

    self.wxw_note_settings =
      if source.is_a?(String) && source.valid_encoding? && source.bytesize <= Account::NOTE_LENGTH_HARD_LIMIT && source.present? && wxw_note_nodes(source)
        { 'format' => 'mfm', 'source' => source, 'summary_digest' => Digest::SHA256.hexdigest(note.to_s) }
      end
  end

  def wxw_note_formatter(federation: false)
    return super unless wxw_content_type == Wxw::MisskeyMfm::MIME

    source = if local?
               note
             elsif wxw_note_settings['summary_digest'] == Digest::SHA256.hexdigest(note.to_s)
               wxw_note_settings['source']
             end
    return if source.blank?

    nodes = wxw_note_nodes(source)
    return unless nodes

    Wxw::MisskeyMfm::Formatter.new(
      source,
      nodes: nodes, domain: domain, enhanced: !federation, federation: federation,
      federated_emojis: (emojis if federation)
    )
  end

  def wxw_federated_display_name
    return display_name unless display_name.to_s.include?(':')

    Wxw::MisskeyMfm::EmojiSpacing.in_name(display_name, emojis)
  end

  private

  def wxw_note_nodes(source)
    return @wxw_note_nodes if @wxw_parsed_note == source

    @wxw_note_nodes = Wxw::MisskeyMfm::Parser.new(source).parse
    @wxw_parsed_note = source.dup.freeze
    @wxw_note_nodes
  rescue Wxw::MisskeyMfm::Parser::Limit
    nil
  end

  def validate_mfm_note
    errors.add(:note, :wxw_mfm_complexity) if note.present? && !wxw_note_nodes(note)
  end

  def validate_federated_display_name
    # Account#emojis may still contain the previous name's shortcodes.
    @emojis = nil
    name = display_name.to_s
    limit = Account::DISPLAY_NAME_LENGTH_LIMIT
    return if name.length > limit || name.length + name.count(':') <= limit

    length = wxw_federated_display_name.length
    errors.add(:display_name, :wxw_federated_display_name_too_long, length: length, limit: limit) if length > limit
  end
end
