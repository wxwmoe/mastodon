# frozen_string_literal: true

module Wxw::RichTextProfile
  extend ActiveSupport::Concern

  included do
    attribute :wxw_bio, :json
    validates :wxw_bio_format, inclusion: { in: :wxw_bio_formats }, if: -> { local? && will_save_change_to_wxw_bio? }
    after_save :persist_wxw_bio, if: :saved_change_to_wxw_bio?
  end

  def wxw_bio
    return self[:wxw_bio] if attribute_came_from_user?('wxw_bio')

    wxw_account_setting&.settings&.fetch('bio', nil)
  end

  def wxw_bio=(value)
    return if wxw_bio == value

    wxw_bio_will_change!
    super
  end

  def wxw_bio_format
    wxw_bio ? wxw_bio['format'] : 'plain'
  end

  def wxw_bio_formats
    %w(plain markdown html)
  end

  def wxw_bio_format=(format)
    self.wxw_bio = format == 'plain' ? nil : { 'format' => format }
  end

  def wxw_bio_formatter(federation: false)
    return unless local? && %w(markdown html).include?(wxw_bio_format)

    Wxw::HtmlFormatter.new(note, content_type: Wxw::PostFormat::CONTENT_TYPES.fetch(wxw_bio_format))
  end

  private

  def persist_wxw_bio
    Wxw::AccountSetting.write_key(id, 'bio', self[:wxw_bio])
    association(:wxw_account_setting).reset
  end
end
