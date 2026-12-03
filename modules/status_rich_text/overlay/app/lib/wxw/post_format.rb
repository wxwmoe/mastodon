# frozen_string_literal: true

class Wxw::PostFormat
  CONTENT_TYPES = {
    'plain' => 'text/plain',
    'mfm' => (Wxw::MisskeyMfm::MIME if defined?(Wxw::MisskeyMfm)),
    'markdown' => 'text/markdown',
    'html' => 'text/html',
  }.compact.freeze

  MARKDOWN_OPTIONS = {
    parse: { smart: false },
    render: { hardbreaks: false, unsafe: true, github_pre_lang: false, escaped_char_spans: false, width: 0 },
    extension: {
      strikethrough: true,
      highlight: true,
      tagfilter: false,
      table: false,
      autolink: false,
      tasklist: false,
      shortcodes: false,
      header_ids: nil,
      footnotes: false,
      superscript: false,
      subscript: false,
    },
  }.freeze
  MARKDOWN_PLUGINS = { syntax_highlighter: nil }.freeze

  class << self
    def stored_format(content_type, formats: CONTENT_TYPES)
      return if content_type.nil? || content_type == 'text/plain'

      formats.key(content_type) || raise(ArgumentError, 'Invalid content type')
    end

    def incoming_source(object)
      source = object['source']
      if source.is_a?(Hash) && source['mediaType'].is_a?(String) && source['mediaType'].partition(';').first.strip.casecmp?('text/markdown')
        text = source['content']
        return ['text/markdown', text] if text.is_a?(String) && text.valid_encoding? && text.present?
      end

      return unless defined?(Wxw::MisskeyMfm)

      mfm = Wxw::MisskeyMfm.incoming(object)
      [Wxw::MisskeyMfm::MIME, mfm] if mfm
    end

    def render(text, content_type, status = nil)
      return '' if text.blank?

      normalize_whitespace(sanitize(raw_html(text, content_type), status))
    rescue ArgumentError
      # Nokogiri rejects excessively deep HTML; display that input literally.
      ERB::Util.h(text)
    end

    def sanitize(html, status = nil)
      return status.wxw_sanitize_html(html) if status

      Sanitize.fragment(html, Sanitize::Config::MASTODON_STRICT)
    end

    def raw_html(text, content_type, &block)
      content_type == 'text/markdown' ? markdown(text, &block) : text
    end

    def normalize_whitespace(html)
      fragment = Nokogiri::HTML5.fragment(html)
      previous = nil
      reset = lambda do
        if previous&.text?
          previous.content = previous.content.delete_suffix(' ')
          previous.remove if previous.content.empty?
        end
        previous = nil
      end

      # Mastodon's pre-wrap must not turn HTML formatting whitespace into breaks.
      visit = lambda do |parent|
        parent.children.each do |node|
          if node.text?
            content = node.content.gsub(/[\t\n\f\r ]+/, ' ')
            content.delete_prefix!(' ') if previous.nil? || (previous.text? && previous.content.end_with?(' '))
            node.content = content
            if content.empty?
              node.remove
            else
              previous = node
            end
          elsif node.element?
            block = %w(p div br hr blockquote pre ul ol li dl dt dd details summary header footer hgroup h1 h2 h3 h4 h5 h6).include?(node.name)
            reset.call if block
            if %w(pre code).include?(node.name)
              previous = node unless node.content.empty?
            else
              visit.call(node)
            end
            reset.call if block
          end
        end
      end

      visit.call(fragment)
      reset.call
      fragment.inner_html(preserve_newline: true)
    end

    private

    def markdown(text)
      prefix = "wxw#{SecureRandom.hex}x"
      prefix = "wxw#{SecureRandom.hex}x" while text.include?(prefix)
      placeholders = %w(_ * ~ =).to_h { |character| [character, "#{prefix}#{character.ord}x"] }
      # Preserve existing escapes for Markdown to consume.
      source = text.gsub(FetchLinkCardService::URL_PATTERN) do
        before, url = Regexp.last_match.captures
        before + url.gsub(/\\.|[_*~]|=(?!=*\z)/) { |token| placeholders.fetch(token, token) }
      end
      source.gsub!(/(_{1,2})(@#{Account::USERNAME_RE}(?:@[[:word:]]+(?:[.-]+[[:word:]]+)*)?)\1/) do
        delimiter, mention = Regexp.last_match.captures
        delimiter + mention.gsub(/_(?!_*\z)/, placeholders['_']) + delimiter
      end
      # Keep native identifiers intact inside prose, code, and raw HTML.
      source.gsub!(Regexp.union(Account::MENTION_RE, CustomEmoji::SCAN_RE, /[#＃](?:#{Tag::HASHTAG_NAME_PAT})/)) do |entity|
        entity.gsub('_', placeholders['_'])
      end

      document = Commonmarker.parse(source, options: MARKDOWN_OPTIONS)
      has_image = false
      document.walk do |node|
        next unless node.type == :image

        has_image = true
        # CommonMark source positions omit multiline image titles; serialize the
        # image itself so its label, destination, and title remain visible.
        literal = node.to_commonmark(options: MARKDOWN_OPTIONS, plugins: MARKDOWN_PLUGINS).delete_suffix("\n")
        node.replace(Commonmarker::Node.new(:text, content: literal))
      end
      yield(document, source, placeholders) if block_given? && !has_image
      html = document.to_html(options: MARKDOWN_OPTIONS, plugins: MARKDOWN_PLUGINS)
      html.gsub!(Regexp.union(placeholders.values), placeholders.invert)
      html
    end
  end
end
