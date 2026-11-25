# frozen_string_literal: true

module Wxw::EmojiMembers
  ARTWORK = JSON.load_file(Rails.root.join('app/javascript/mastodon/features/emoji/emoji_map.json')).freeze
  # Use the emoji presentation spelling when several spellings share a drawing.
  NATIVE = ARTWORK.keys.group_by { |emoji| ARTWORK.fetch(emoji) }.transform_values { |forms| forms.max_by(&:length) }.freeze

  def self.unicode(value)
    NATIVE[ARTWORK[value]]
  end

  def self.english_name(emoji)
    @english_names ||= begin
      dataset = 'node_modules/emojibase-data/en/compact.json'
      file = Rails.root.join(dataset)
      unless file.file?
        manifest = JSON.load_file(Rails.root.join(Vite.config.manifest_path))
        file = Rails.root.join(Vite.config.out_dir, manifest.fetch("../../#{dataset}").fetch('file'))
      end
      JSON.load_file(file).each_with_object({}) do |entry, names|
        [entry, *entry['skins']].each { |item| names[item.fetch('unicode').delete("\uFE0F")] = item.fetch('label') }
      end
    end
    @english_names.fetch(emoji.delete("\uFE0F"))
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
end
