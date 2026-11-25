# frozen_string_literal: true

module Wxw::EntityExtraction
  def self.for_length(text)
    unless text.include?('://')
      return [] unless text.include?('@')

      return Extractor.extract_mentions_or_lists_with_indices(text)
    end

    searchable = Extractor.wxw_entity_search_text(text)
    urls = Extractor.extract_urls_with_indices(searchable, extract_url_without_protocol: false)
    mentions = Extractor.extract_mentions_or_lists_with_indices(searchable)
    Extractor.remove_overlapping_entities(urls + mentions)
  end

  def self.call(extractor, text, options)
    [
      -> { extractor.extract_urls_with_indices(text, options) },
      -> { extractor.extract_hashtags_with_indices(text, check_url_overlap: false) },
      -> { extractor.extract_mentions_or_lists_with_indices(text) },
      -> { extractor.extract_extra_uris_with_indices(text) },
    ].flat_map do |extract|
      extract.call
    rescue Regexp::TimeoutError
      []
    end
  end
end
