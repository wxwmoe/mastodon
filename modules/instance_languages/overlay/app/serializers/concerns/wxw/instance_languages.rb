# frozen_string_literal: true

module Wxw::InstanceLanguages
  def languages
    codes = ENV.fetch('WXW_INSTANCE_LANGUAGES', '').downcase.split(',').map(&:strip)
    codes.select { |code| LanguagesHelper::ISO_639_1.key?(code.to_sym) }.uniq.presence || object.languages
  end
end
