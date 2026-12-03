# frozen_string_literal: true

module Wxw::MisskeyMfm::EmojiSpacing
  NON_SEPARATOR = /[^[:space:]\u200B]/
  NAME_PARTS = /(:#{CustomEmoji::SHORTCODE_RE_FRAGMENT}:)/
  HTML_PARTS = /(\0:[^:\0]+:|<(?:[^"'<>]|"[^"]*"|'[^']*')*>)/

  def self.in_name(name, emojis)
    return name if emojis.empty?

    codes = emojis.to_set { |emoji| ":#{emoji.shortcode}:" }
    join(name.split(NAME_PARTS)) { |part| codes.include?(part) }
  end

  # The MFM parser rejects NUL in source. Only parsed emoji carry this marker
  # in the renderer's escaped HTML, so literal text and attributes stay intact.
  def self.in_html(html)
    return html unless html.include?("\0")

    join(html.split(HTML_PARTS), html: true) { |part| part.delete_prefix!("\0") }
  end

  def self.join(parts, html: false)
    previous = nil
    previous_emoji = false
    parts.each do |part|
      next if part.empty?

      if html && part.start_with?('<')
        previous = nil if Wxw::HtmlFormatter::BLOCKS.include?(part[%r{\A</?([a-z0-9]+)}, 1])
        next
      end

      emoji = yield(part)
      if previous && previous_emoji && NON_SEPARATOR.match?(part[0])
        previous << "\u200B"
      elsif previous && emoji && NON_SEPARATOR.match?(previous[-1])
        part.prepend("\u200B")
      end
      previous = part
      previous_emoji = emoji
    end
    parts.join
  end
  private_class_method :join
end
