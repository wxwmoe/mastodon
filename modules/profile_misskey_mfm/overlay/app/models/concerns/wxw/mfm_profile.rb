# frozen_string_literal: true

module Wxw::MfmProfile
  extend ActiveSupport::Concern

  included do
    validate :validate_mfm_bio, if: -> { local? && wxw_bio_format == 'mfm' && (will_save_change_to_note? || will_save_change_to_wxw_bio?) }
  end

  def wxw_bio_formats
    super.insert(1, 'mfm')
  end

  def wxw_import_mfm_bio(summary, source, only_key:)
    # A key refresh may omit both parts of an existing MFM biography.
    return if only_key && wxw_bio_format == 'mfm'

    self.note = (summary || '')[0...Account::NOTE_LENGTH_HARD_LIMIT]
    return if only_key

    bio = if source.is_a?(String) && source.valid_encoding? && source.bytesize <= Account::NOTE_LENGTH_HARD_LIMIT && source.present? && wxw_bio_nodes(source)
            { 'format' => 'mfm', 'source' => source, 'summary_digest' => Digest::SHA256.hexdigest(note.to_s) }
          end
    self.wxw_bio = bio
  end

  def wxw_bio_formatter(federation: false)
    return super unless wxw_bio_format == 'mfm'

    source = if local?
               note
             elsif wxw_bio['summary_digest'] == Digest::SHA256.hexdigest(note.to_s)
               wxw_bio['source']
             end
    return if source.blank?

    nodes = wxw_bio_nodes(source)
    Wxw::MisskeyMfm::Formatter.new(source, nodes: nodes, domain: domain, enhanced: !federation, federation: federation) if nodes
  end

  def wxw_federated_display_name
    return display_name unless display_name.to_s.include?(':')

    codes = emojis.map(&:shortcode).to_set
    previous_end = nil
    display_name.gsub(CustomEmoji::DISPLAY_NAME_RE) do |match|
      token = Regexp.last_match
      next match unless codes.include?(token[1])

      start = token.begin(0)
      prefix = "\u200B" unless start == previous_end || (start.positive? && display_name[start - 1] == "\u200B")
      previous_end = token.end(0)
      suffix = "\u200B" unless display_name[previous_end] == "\u200B"
      "#{prefix}#{match}#{suffix}"
    end
  end

  private

  def wxw_bio_nodes(source)
    return @wxw_bio_nodes if @wxw_parsed_bio == source

    @wxw_bio_nodes = Wxw::MisskeyMfm::Parser.new(source).parse
    @wxw_parsed_bio = source.dup.freeze
    @wxw_bio_nodes
  rescue Wxw::MisskeyMfm::Parser::Limit
    nil
  end

  def validate_mfm_bio
    errors.add(:note, :wxw_mfm_complexity) if note.present? && !wxw_bio_nodes(note)
  end
end
