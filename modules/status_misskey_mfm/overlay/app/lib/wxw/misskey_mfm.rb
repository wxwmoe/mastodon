# frozen_string_literal: true

module Wxw::MisskeyMfm
  MIME = 'text/x.misskeymarkdown'

  def self.incoming(object)
    typed = object['source']
    candidates = []
    candidates << typed['content'] if typed.is_a?(Hash) && typed['mediaType'].is_a?(String) && typed['mediaType'].partition(';').first.strip.casecmp?(MIME)
    candidates << object['_misskey_content']
    candidates.find do |source|
      next unless source.is_a?(String) && source.valid_encoding? && source.present?

      Parser.new(source).parse
    rescue Parser::Limit
      false
    end
  end
end
