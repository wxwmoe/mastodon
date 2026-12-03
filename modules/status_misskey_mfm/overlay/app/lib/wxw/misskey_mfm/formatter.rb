# frozen_string_literal: true

class Wxw::MisskeyMfm::Formatter < TextFormatter
  BLOCKS = %i(quote center block_code math_block search).freeze
  LINKS = %i(link url).freeze
  OTHER_FUNCTIONS = %w(ruby unixtime).freeze
  MOTION = %w(jelly tada jump bounce spin shake twitch rainbow).freeze
  ITALIC_FALLBACKS = (MOTION + %w(sparkle blur flip rotate position scale clickable)).freeze
  EFFECTS = (ITALIC_FALLBACKS + %w(font fg bg border x2 x3 x4)).freeze
  FONTS = %w(serif monospace cursive fantasy emoji math).freeze
  BORDERS = %w(hidden dotted dashed solid double groove ridge inset outset).freeze
  ELEMENTS = { bold: 'strong', italic: 'em', strike: 'del', small: 'small', center: 'div', quote: 'blockquote' }.freeze

  def initialize(text, options = {})
    super
    @nodes = options[:nodes] || Wxw::MisskeyMfm::Parser.new(text).parse
  end

  def rich?
    true
  end

  def to_s
    body = render(@nodes)
    body = Wxw::MisskeyMfm::EmojiSpacing.in_html(body) if options[:federation]
    body = wrap('div', body, marker('root')) if options[:enhanced]
    html = add_quote_fallback(body)
    html = Sanitize.fragment(html, Sanitize::Config::MASTODON_STRICT) unless options[:enhanced]
    html.html_safe # rubocop:disable Rails/OutputSafety
  end

  def entity_text
    leaves.filter_map { |node| "##{node.value}" if node.type == :hashtag }.join(' ')
  end

  def emoji_text
    leaves.filter_map { |node| node.value if node.type == :emoji }.join(' ')
  end

  def rewrite_mentions
    return text unless text.include?('@')

    source = nil
    cursor = 0
    leaves.each do |node|
      next unless node.type == :mention

      original = "@#{node.value}"
      replacement = yield(original, node.value)
      next if replacement == original

      source ||= +''
      source << text.byteslice(cursor...node.range.begin) << replacement
      cursor = node.range.end
    end
    source ? source << text.byteslice(cursor..) : text
  end

  def urls
    link_nodes.filter_map { |node| http_uri(node.value) }
  end

  def preview_urls
    link_nodes.filter_map { |node| http_uri(node.value) unless node.args['silent'] }
  end

  def plain_text
    PlainTextFormatter.new(render(@nodes, entities: false), false).to_s
  end

  def antispam_text
    [plain_text, *urls].join("\n")
  end

  private

  def federated_shortcodes
    @federated_shortcodes ||= begin
      emojis = options[:federated_emojis] || CustomEmoji.from_text(emoji_text, options[:domain])
      emojis.to_set { |emoji| ":#{emoji.shortcode}:" }
    end
  end

  def leaves
    @leaves ||= begin
      walk = lambda do |nodes|
        nodes.flat_map do |node|
          known = node.type != :function || EFFECTS.include?(node.value) || OTHER_FUNCTIONS.include?(node.value)
          known ? [node, *walk.call(node.children)] : []
        end
      end
      walk.call(@nodes)
    end
  end

  def link_nodes
    leaves.select { |node| LINKS.include?(node.type) }
  end

  def http_uri(value)
    uri = Addressable::URI.parse(value).normalize
    uri if %w(http https).include?(uri.scheme) && uri.host.present? && URI.parse(uri.to_s).host.present?
  rescue Addressable::URI::InvalidURIError, IDN::Idna::IdnaError, URI::InvalidURIError
    nil
  end

  def wrap(tag, body, attributes = {})
    attrs = attributes.compact.map { |key, value| %( #{key}="#{ERB::Util.h(value)}") }.join
    "<#{tag}#{attrs}>#{body}</#{tag}>"
  end

  def marker(name, args = {})
    return {} unless options[:enhanced]

    { 'class' => "wxw-mfm-#{name}" }.merge(args.compact.transform_keys { |k| "data-wxw-mfm-#{k}" })
  end

  def line_text(value)
    ERB::Util.h(value).gsub(/\r\n?|\n/, '<br>')
  end

  def render(nodes, entities: true)
    nodes.map.with_index do |node, index|
      if entities && node.type == :text
        value = node.value
        value = value.sub(/\A(?:\r\n?|\n)/, '') if index.positive? && BLOCKS.include?(nodes[index - 1].type)
        value = value.sub(/(?:\r\n?|\n)\z/, '') if BLOCKS.include?(nodes[index + 1]&.type)
        node = node.with(value: value) unless value.equal?(node.value)
      end
      render_node(node, entities)
    end.join
  end

  def render_node(node, entities)
    return ruby_content(node, entities) if node.type == :function && node.value == 'ruby'
    return zoom_content(node, entities) if node.type == :function && %w(x2 x3 x4).include?(node.value)

    if entities && options[:federation]
      return federated_italic('em', node) if node.type == :italic
      return federated_italic('i', node) if node.type == :tada || (node.type == :function && ITALIC_FALLBACKS.include?(node.value))
    end

    content = render(node.children, entities: entities)
    if (element = ELEMENTS[node.type])
      content = content.delete_prefix('<br>').delete_suffix('<br>') if node.type == :center
      attrs = node.type == :center ? { 'style' => 'text-align: center;' } : {}
      return wrap(element, content, attrs)
    end

    case node.type
    when :text
      value = line_text(node.value)
      options[:enhanced] ? value.gsub(/:[a-zA-Z0-9_+-]+:/) { |code| wrap('span', code, marker('plain')) } : value
    when :emoji
      shortcode = line_text(node.value)
      return options[:emoji_images].fetch(node.value, shortcode) if entities && options[:emoji_images]

      entities && options[:federation] && federated_shortcodes.include?(node.value) ? "\0#{shortcode}" : shortcode
    when :plain then wrap('span', line_text(node.value), marker('plain'))
    when :code, :math_inline then wrap('code', ERB::Util.h(node.value))
    when :math_block
      code = wrap('code', ERB::Util.h(node.value))
      entities && options[:federation] ? wrap('pre', code) : code
    when :block_code
      lang = node.args['lang'].presence
      wrap('pre', wrap('code', ERB::Util.h(node.value), 'class' => ("language-#{lang}" if lang)))
    when :mention
      acct = node.value
      acct = "#{acct}@#{options[:domain]}" if options[:domain] && !acct.include?('@')
      entities ? link_to_mention(screen_name: acct) : ERB::Util.h("@#{node.value}")
    when :hashtag then entities ? link_to_hashtag(hashtag: node.value) : ERB::Util.h("##{node.value}")
    when :url, :link
      uri = http_uri(node.value)
      label = node.type == :url ? ERB::Util.h(node.value) : content
      uri ? wrap('a', label, 'href' => uri.to_s, 'rel' => 'nofollow noopener noreferrer', 'target' => '_blank') : label
    when :search
      href = "https://www.google.com/search?#{URI.encode_www_form(q: node.value)}"
      wrap('span', wrap('a', line_text("#{node.value} #{node.args['label']}"), 'href' => href, 'rel' => 'nofollow noopener noreferrer', 'target' => '_blank'), marker('search', 'query' => node.value, 'label' => node.args['label']))
    when :tada then effect('tada', {}, content)
    when :function
      case node.value
      when 'unixtime' then time_content(node, content)
      when 'clickable' then content
      when *EFFECTS then effect(node.value, node.args, content)
      else line_text(text.byteslice(node.range))
      end
    end
  end

  def zoom_content(node, entities)
    level = @zoom_depth.to_i
    @zoom_depth = level + 1
    body = render(node.children, entities: entities)
    size = { 'x2' => 200, 'x3' => 400, 'x4' => 600 }.fetch(node.value)
    size = (size / 2) + 50 if level == 1
    size = 100 if level >= 2
    wrap(entities && options[:federation] ? 'b' : 'span', body, 'style' => "font-size: #{size}%;")
  ensure
    @zoom_depth = level
  end

  def federated_italic(tag, node)
    previous = @federated_italic
    @federated_italic = true
    wrap(tag, render(node.children))
  ensure
    @federated_italic = previous
  end

  def styled_effect(body, style, attributes = {})
    if options[:federation]
      style = "#{style} font-style: normal;" unless @federated_italic
      wrap('i', body, 'style' => style)
    else
      wrap('span', body, attributes.merge('style' => style))
    end
  end

  def ruby_content(node, entities)
    last = node.children.last
    return render(node.children, entities: entities) unless last&.type == :text

    if node.children.one?
      text, reading = last.value.split(' ', 3)
      base = line_text(text)
    else
      base = render(node.children[0...-1], entities: entities)
      reading = last.value.strip
    end
    return render(node.children, entities: entities) if reading.blank?

    annotation = wrap('rt', line_text(reading))
    annotation = "<rp>(</rp>#{annotation}<rp>)</rp>" if entities && options[:federation]
    wrap('ruby', base + annotation)
  end

  def time_content(node, content)
    value = node.children.first&.value
    return content unless node.children.one? && value.is_a?(String) && value.match?(/\A-?\d{1,12}\z/)

    stamp = Time.at(value.to_i).utc
    return content unless (1..9999).cover?(stamp.year)

    wrap('time', stamp.strftime('%F %T UTC'), marker('unixtime').merge('datetime' => stamp.iso8601))
  end

  def number(value, default, range)
    return default unless value.is_a?(String) && value.match?(/\A-?(?:\d{1,6}(?:\.\d{1,6})?|\.\d{1,6})\z/)

    bounded = value.to_f.clamp(range.begin, range.end)
    bounded == bounded.to_i ? bounded.to_i : bounded
  end

  def duration(value, allow_negative: false)
    return unless value.is_a?(String) && value.match?(/\A-?(?:\d{1,5}(?:\.\d{1,4})?|\.\d{1,4})(?:ms|s)\z/)

    value if allow_negative || !value.to_f.negative?
  end

  def color(value, default)
    value.is_a?(String) && value.match?(/\A(?:[a-f0-9]{3,4}|[a-f0-9]{6}|[a-f0-9]{8})\z/i) ? "##{value}" : default
  end

  def effect(name, args, body)
    attrs = {}
    style = nil
    case name
    when *MOTION
      attrs['speed'] = duration(args['speed'])
      attrs['delay'] = duration(args['delay'], allow_negative: true)
      if name == 'spin'
        attrs['axis'] = %w(x y).find { |axis| args[axis] }
        attrs['direction'] = args['left'] ? 'reverse' : ('alternate' if args['alternate'])
      end
    when 'flip'
      attrs['axis'] = if args['v']
                        args['h'] ? 'both' : 'y'
                      else
                        'x'
                      end
    when 'font'
      family = FONTS.find { |f| args[f] }
      return body unless family
      return styled_effect(body, "font-family: #{family};") if Sanitize::RichTextStyles::KEYWORDS.fetch('font-family').include?(family)

      attrs['font'] = family
      style = "font-family: #{family == 'math' ? 'serif' : 'sans-serif'}"
    when 'fg', 'bg'
      property = name == 'fg' ? 'color' : 'background-color'
      return styled_effect(body, "#{property}: #{color(args['color'], '#f00')};")
    when 'border'
      border = BORDERS.include?(args['style']) ? args['style'] : 'solid'
      portable = Sanitize::RichTextStyles::KEYWORDS.fetch('border-style').include?(border)
      attrs['border'] = border unless portable
      attrs['clip'] = 'off' if args['noclip']
      style = "border-style: #{portable ? border : (border == 'hidden' ? 'none' : 'solid')}; border-width: #{number(args['width'], 1, 0..32)}px; border-radius: #{number(args['radius'], 0, 0..128)}px"
      border_color = color(args['color'], nil)
      style += "; border-color: #{border_color}" if border_color
    when 'scale', 'position'
      default = name == 'scale' ? 1 : 0
      range = name == 'scale' ? -5..5 : -50..50
      %w(x y).each { |axis| attrs[axis] = number(args[axis], default, range) }
    when 'rotate'
      attrs['deg'] = number(args['deg'], 90, -3600..3600)
    end
    attributes = name == 'border' && attrs.empty? ? {} : marker(name, attrs)
    return styled_effect(body, Sanitize::RichTextStyles.sanitize(style), attributes) if style

    wrap('span', body, attributes)
  end
end
