# frozen_string_literal: true

module Wxw::EmojiMembers
  ARTWORK = JSON.load_file(Rails.root.join('app/javascript/mastodon/features/emoji/emoji_map.json')).freeze
  # Use the emoji presentation spelling when several spellings share a drawing.
  NATIVE = ARTWORK.keys.group_by { |emoji| ARTWORK.fetch(emoji) }.transform_values { |forms| forms.max_by(&:length) }.freeze

  def self.unicode(value)
    NATIVE[ARTWORK[value]]
  end

  def self.parse(input, selected_ids: [], scope: CustomEmoji.listed)
    tokens = input.split(/[[:space:],，]+/).reject(&:empty?)
    codes = tokens.to_h { |token| [token, token.delete_prefix(':').delete_suffix(':')] }
    by_code = scope.where(shortcode: codes.values).pluck(:shortcode, :id).to_h
    raise ActionController::BadRequest unless scope.where(id: selected_ids).count == selected_ids.size

    members = selected_ids.dup
    invalid = []
    tokens.each do |token|
      if (id = by_code[codes.fetch(token)])
        members << id
      else
        natives = token.grapheme_clusters.map { |glyph| unicode(glyph) }
        natives.all? ? members.concat(natives) : invalid << token
      end
    end
    [members.uniq, invalid.uniq]
  end

  def self.identifiers(items)
    by_id = CustomEmoji.listed.where(id: items.grep(Integer)).pluck(:id, :shortcode).to_h
    items.filter_map { |item| item.is_a?(Integer) ? (":#{by_id[item]}:" if by_id.key?(item)) : item }
  end
end
