# frozen_string_literal: true

class Wxw::HtmlFormatter < TextFormatter
  BLOCKS = %w(p div br hr blockquote pre ul ol li dl dt dd details summary header footer hgroup h1 h2 h3 h4 h5 h6).freeze
  PROSE_ELEMENTS = (Sanitize::Config::MASTODON_STRICT[:elements] - %w(a code pre) + %w(div h1 h2 h3 h4 h5 h6)).freeze
  ENTITY_PREFIX = /[@＠#＃:]/
  MentionEdit = Data.define(:node, :range, :original, :replacement, :source_range)
  private_constant :MentionEdit

  def self.for_status(status, options = {})
    new(status.text, options.merge(content_type: status.wxw_content_type, source_status: status))
  end

  def self.format_status(status, options = {})
    return for_status(status, options).to_s if status.local?

    HtmlAwareFormatter.new(status.text, false, options).to_s
  end

  def self.format(text, local, options = {})
    local ? new(text, options).to_s : HtmlAwareFormatter.new(text, false, options).to_s
  end

  def self.status_plain_text(status)
    return for_status(status).plain_text if status.local?

    PlainTextFormatter.new(status.text, status.local?).to_s
  end

  def rich?
    %w(text/markdown text/html).include?(options[:content_type])
  end

  def to_s
    return super unless rich?

    fragment = document.dup
    prose_entities(fragment).each do |node, entities|
      entities.each do |entity|
        next unless entity[:screen_name]

        username, domain = entity[:screen_name].split('@')
        domain = TagManager.instance.normalize_domain(domain) unless TagManager.instance.local_domain?(domain)
        entity[:screen_name] = [username, domain].compact.join('@')
      end
      formatter = TextFormatter.new(node.text, options.merge(multiline: false, quoted_status: nil))
      formatter.instance_variable_set(:@entities, entities)
      node.replace(formatter.to_s)
    end

    # Share the Mastodon allowlist and link protocol rules with remote content.
    html = Wxw::PostFormat.sanitize(fragment.inner_html(preserve_newline: true), options[:source_status]).strip
    with_quote = add_quote_fallback(html)
    # Raw markup can change structure when elements are removed. Keep the
    # second strict pass for it and for any newly inserted quote markup.
    raw_markup = options[:content_type] == 'text/html' || text.include?('<')
    html = Wxw::PostFormat.sanitize(with_quote, options[:source_status]) if raw_markup || !with_quote.equal?(html)
    Wxw::PostFormat.normalize_whitespace(html).html_safe # rubocop:disable Rails/OutputSafety
  end

  def entity_text
    return text unless rich?

    prose_entities(document).flat_map { |node, entities| entities.map { |entity| node.text[entity[:indices].first...entity[:indices].last] } }.join(' ')
  end

  def rewrite_mentions(&resolve)
    return text.gsub(Account::MENTION_RE) { |match| yield match, Regexp.last_match(1) } unless rich?
    return text unless text.include?('@')

    markdown = options[:content_type] == 'text/markdown'
    previously_parsed = @document
    markdown_source = nil
    capture = ->(tree, prepared, placeholders) { markdown_source = [tree, prepared, placeholders] }
    fragment = document(&capture).dup
    mentions = mention_edits(fragment, &resolve)
    changes = mentions.reject { |edit| edit.original == edit.replacement }
    return text if changes.empty?

    # Other formatter calls can have already built the DOM without requesting source positions.
    candidate = if markdown
                  parse_document(text, &capture) if previously_parsed
                  Wxw::MarkdownMentionRanges.new(text, *markdown_source).rewrite(mentions) if markdown_source
                else
                  rewrite_html_mentions(changes)
                end
    return candidate if candidate && matches_mention_edits?(candidate, fragment, changes)

    rewrite_mention_source(fragment, changes)
  end

  def plain_text
    return PlainTextFormatter.new(text, true).to_s unless rich?

    PlainTextFormatter.new(rendered_html, false).to_s
  end

  def antispam_text
    return text unless rich?

    [CGI.unescapeHTML(rendered_html), plain_text, *urls].join("\n")
  end

  def urls
    return text.scan(FetchLinkCardService::URL_PATTERN).map { |array| Addressable::URI.parse(array[1]).normalize } unless rich?

    entities = prose_entities(document)
    links = document.xpath('.//a | .//text()').flat_map do |node|
      next [] if node.ancestors.any? { |parent| parent.element? && !PROSE_ELEMENTS.include?(parent.name) }

      node.element? ? [node['href']].compact : entities.fetch(node, []).filter_map { |entity| entity[:url] }
    end

    links.filter_map do |link|
      uri = Addressable::URI.parse(link).normalize
      uri if %w(http https).include?(uri.scheme) && URI.parse(uri.to_s).host.present?
    rescue Addressable::URI::InvalidURIError, IDN::Idna::IdnaError, URI::InvalidURIError
      nil
    end
  end

  private

  def mention_edits(fragment)
    mentions = prose_entities(fragment) do |context|
      context.to_enum(:scan, Account::MENTION_RE).map do
        match = Regexp.last_match
        { screen_name: match[1], indices: [match.char_begin(0), match.char_end(0)] }
      end
    end
    mentions.flat_map do |node, entities|
      value = node.text
      entities.map do |entity|
        range = entity[:indices].first...entity[:indices].last
        original = value[range]
        MentionEdit.new(node, range, original, yield(original, entity[:screen_name]), entity[:source_range])
      end
    end
  end

  def rewrite_html_mentions(changes)
    cursor = 0
    source = +''
    changes.sort_by { |edit| edit.source_range.begin }.each do |edit|
      range = edit.source_range
      return nil if range.begin < cursor || text[range] != edit.original

      source << text[cursor...range.begin] << edit.replacement
      cursor = range.end
    end
    source << text[cursor..]
  end

  def matches_mention_edits?(candidate, fragment, changes)
    originals = {}
    changes.group_by(&:node).each do |node, group|
      originals[node] = node.text
      rewritten = originals[node].dup
      group.reverse_each { |edit| rewritten[edit.range] = edit.replacement }
      node.content = rewritten
    end
    parse_document(candidate).inner_html(preserve_newline: true) == fragment.inner_html(preserve_newline: true)
  ensure
    originals.each { |node, value| node.content = value }
  end

  def rewrite_mention_source(fragment, changes)
    replacements = Hash.new { |hash, key| hash[key] = {} }
    changes.each do |edit|
      original = edit.node.text
      rewritten = original.dup
      rewritten[edit.range] = edit.replacement
      edit.node.content = rewritten
      replacements[edit.original][Digest::SHA256.hexdigest(fragment.inner_html(preserve_newline: true))] = edit.replacement
      edit.node.content = original
    end

    edits = []
    replacements.each do |match, expected|
      text.to_enum(:scan, Regexp.new(Regexp.escape(match))).each do
        range = Regexp.last_match.char_begin(0)...Regexp.last_match.char_end(0)
        expected.values.uniq.each do |replacement|
          candidate = text.dup
          candidate[range] = replacement
          rendered = parse_document(candidate).inner_html(preserve_newline: true)
          next unless expected[Digest::SHA256.hexdigest(rendered)] == replacement

          edits << [range, replacement]
          break
        end
      end
    end

    edits.sort_by { |range, _| -range.begin }.each_with_object(text.dup) { |(range, replacement), source| source[range] = replacement }
  end

  def prose_entities(fragment)
    return {} unless text.match?(ENTITY_PREFIX)

    context = +''
    nodes = []
    append_context(fragment, context, nodes)
    entities = block_given? ? yield(context) : extract_entities(context)

    entities.sort_by { |entity| entity[:indices].first }.each_with_object({}) do |entity, result|
      first, last = entity[:indices]
      node, offset, ending = nodes.bsearch { |_, _, finish| finish > first }
      # Inline markup is not a word boundary. Keep split entities literal, and
      # retain link/code text as context without extracting entities from it.
      next unless node && first >= offset && last <= ending

      source_range = literal_ranges[first...last]
      next unless source_range

      (result[node] ||= []) << entity.merge(indices: [first - offset, last - offset], source_range: source_range)
    end
  end

  def extract_entities(source)
    return [] unless source.match?(ENTITY_PREFIX)

    # Protocol URLs, mentions and tags cannot cross ASCII whitespace or angle brackets.
    # Keep their delimiters and character indices while skipping prose in the URL regexp.
    searchable = source.gsub(/[^ \t\r\n<>]+/) do |token|
      token.match?(ENTITY_PREFIX) ? token : ' ' * token.length
    end
    Extractor.extract_entities_with_indices(searchable, extract_url_without_protocol: false)
  end

  def append_context(node, context, nodes, offset = 0, excluded = false)
    return offset if Sanitize::Config::DEFAULT[:remove_contents].include?(node.name)

    if node.text?
      value = node.text
      context << value
      ending = offset + value.length
      nodes << [node, offset, ending] unless excluded
      ending
    else
      block = BLOCKS.include?(node.name)
      if block
        context << "\n"
        offset += 1
      end
      excluded ||= node.element? && !PROSE_ELEMENTS.include?(node.name)
      node.children.each { |child| offset = append_context(child, context, nodes, offset, excluded) }
      context << "\n" if block
      block ? offset + 1 : offset
    end
  end

  def literal_ranges
    return @literal_ranges if defined?(@literal_ranges)

    blocked = []
    text.to_enum(:scan, /&#(?:x[0-9a-f]+|\d+);?|&[a-z][a-z0-9]*;?|\\[[:punct:]]|\p{Default_Ignorable_Code_Point}|<!--[\s\S]*?-->/i).each do |token|
      match = Regexp.last_match
      next if token.start_with?('&') && Nokogiri::HTML5.fragment(token).text == token

      blocked << (match.char_begin(0)...match.char_end(0))
    end
    candidates = extract_entities(text)
    if options[:content_type] == 'text/markdown'
      context = +''
      nodes = []
      append_context(document, context, nodes)
      mentions = extract_entities(context).filter_map do |entity|
        first, last = entity[:indices]
        node, offset, ending = nodes.bsearch { |_, _, finish| finish > first }
        context[first...last] if entity[:screen_name] && node && first >= offset && last <= ending
      end.uniq
      unless mentions.empty?
        pattern = Regexp.new("(?<=_)(?:#{Regexp.union(mentions.sort_by { |token| -token.length }).source})(?=_)", Regexp::IGNORECASE)
        text.to_enum(:scan, pattern).each do
          match = Regexp.last_match
          candidates << { indices: [match.char_begin(0), match.char_end(0)] }
        end
      end
    end
    # The rendered context supplies boundaries; markup may wrap a whole hashtag.
    text.to_enum(:scan, /[#＃](?:#{Tag::HASHTAG_NAME_PAT})/).each do
      match = Regexp.last_match
      candidates << { indices: [match.char_begin(0), match.char_end(0)] }
    end
    candidates = Extractor.remove_overlapping_entities(candidates).reject do |entity|
      first, last = entity[:indices]
      range = blocked.bsearch { |item| item.end >= first }
      range && range.begin <= last
    end
    @literal_ranges = {}
    return @literal_ranges if candidates.empty?

    # HTML occurrences can carry their exact source ranges. Markdown reference
    # labels and definitions need the same marker for case-equivalent text.
    prefix = "wxw#{SecureRandom.hex}x"
    prefix = "wxw#{SecureRandom.hex}x" while text.include?(prefix)
    shared = {} if options[:content_type] == 'text/markdown'
    lookup = Hash.new { |hash, marker| hash[marker] = {} }
    source = text.dup
    candidates.sort_by { |entity| -entity[:indices].last }.each_with_index do |entity, index|
      first, last = entity[:indices]
      token = text[first...last]
      id = shared ? (shared[token.downcase] ||= index) : index
      marker = "#{prefix}#{id}x"
      lookup[marker][token] = first...last
      source.insert(last, marker)
    end

    fragment = parse_document(source)
    pattern = /#{prefix}\d+x/
    ranges = {}
    fragment.traverse do |node|
      if node.text? || node.cdata?
        restored = +''
        ranges[node] = []
        cursor = 0
        original = node.text
        original.to_enum(:scan, pattern).each do
          match = Regexp.last_match
          restored << original[cursor...match.char_begin(0)]
          lookup.fetch(match[0]).each do |token, source_range|
            ranges[node] << [((restored.length - token.length)...restored.length), source_range] if restored.end_with?(token)
          end
          cursor = match.char_end(0)
        end
        node.content = restored << original[cursor..]
      elsif node.comment?
        node.content = node.content.gsub(pattern, '')
      elsif node.element?
        node.attribute_nodes.each { |attribute| attribute.value = attribute.value.gsub(pattern, '') }
      end
    end

    # Recognition must never change how Markdown or HTML parses the source.
    return @literal_ranges unless fragment.inner_html(preserve_newline: true) == document.inner_html(preserve_newline: true)

    nodes = []
    append_context(fragment, +'', nodes)
    nodes.each do |node, offset, _ending|
      ranges.fetch(node, []).each do |range, source_range|
        @literal_ranges[(offset + range.begin)...(offset + range.end)] = source_range
      end
    end
    @literal_ranges
  end

  def rendered_html
    @rendered_html ||= Wxw::PostFormat.render(text, options[:content_type], options[:source_status])
  end

  def document(&block)
    @document ||= parse_document(text, &block)
  end

  def parse_document(source, &block)
    Nokogiri::HTML5.fragment(Wxw::PostFormat.raw_html(source, options[:content_type], &block))
  rescue ArgumentError
    # Nokogiri rejects excessively deep HTML; keep that input as literal text.
    Nokogiri::HTML5.fragment(ERB::Util.h(source))
  end
end
