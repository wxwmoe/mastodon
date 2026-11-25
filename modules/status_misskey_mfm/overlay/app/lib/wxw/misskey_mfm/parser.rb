# frozen_string_literal: true

require 'strscan'

class Wxw::MisskeyMfm::Parser
  class Limit < StandardError; end

  Node = Data.define(:type, :value, :args, :children, :range)
  MAX_BYTES = 256.kilobytes
  MAX_DEPTH = 24
  MAX_NODES = 32_768
  FORMAT = { '***' => :tada, '**' => :bold, '__' => :bold, '*' => :italic, '_' => :italic, '~~' => :strike,
             '<b>' => :bold, '<i>' => :italic, '<s>' => :strike, '<small>' => :small, '<center>' => :center }.freeze
  CLOSING_TAGS = { '<b>' => '</b>', '<i>' => '</i>', '<s>' => '</s>', '<small>' => '</small>', '<center>' => '</center>' }.freeze
  FORMAT_OPEN = Regexp.union(FORMAT.keys).freeze
  FUNCTION = /\$\[([a-zA-Z0-9_]+)(?:\.([a-zA-Z0-9_=.,#-]+))? /
  URL_RUN = %r{[a-zA-Z0-9.,_/:@%$&?!~=+#-]+}
  TAG_RUN = %r{[^\s\u3000.,!?'"\x23:/\[\]【】()「」（）<>]+}
  PAIRS = { '(' => ')', '[' => ']', '「' => '」', '（' => '）' }.freeze
  SEARCH = /([^\r\n]+?)[ \u3000]+(\[検索\]|検索|\[search\]|search)(?=\r?$|\r)/i
  # Consume ordinary prose in runs. Keep potential closers and URL starts visible.
  PROSE = %r{(?:[^\r\n$<>\[\]?@#＃:`*_~\\h]+|h(?!ttps?://))+}i

  def initialize(source, offset: 0, budget: nil)
    raise Limit if source.bytesize > MAX_BYTES || source.include?("\0")

    @source = source
    @scan = StringScanner.new(source)
    @offset = offset
    @last_closer = {}
    @budget = budget || { nodes: 0, steps: 0, max_steps: (source.bytesize * 12) + 128 }
  end

  def parse(depth = 0)
    read_children(nil, depth).first
  end

  private

  def node(type, start, value = nil, args = {}, children = [])
    raise Limit if (@budget[:nodes] += 1) > MAX_NODES

    Node.new(type, value, args, children, (@offset + start)...(@offset + @scan.pos))
  end

  def read_children(ending, depth, link: false)
    raise Limit if depth > MAX_DEPTH

    children = []
    until @scan.eos?
      if ending == :link
        return [children, false] if @scan.check(/[\r\n]/)
        if @scan.check(/\]\(/) && (url = link_destination)
          return [children, true, url]
        end
      elsif ending && @scan.scan(ending)
        return [children, true]
      end
      raise Limit if (@budget[:steps] += 1) > @budget[:max_steps]

      start = @scan.pos
      part = line_start? && !link ? read_block(start, depth) : nil
      part ||= read_inline(start, depth, link)
      part ||= node(:text, start, @scan.scan(PROSE) || @scan.getch)
      if part.type == :text && children.last&.type == :text
        prev = children.pop
        prev.value << part.value
        part = prev.with(range: prev.range.begin...part.range.end)
      end
      children << part
    end
    [children, false]
  end

  def line_start?
    @scan.pos.zero? || [10, 13].include?(@source.getbyte(@scan.pos - 1))
  end

  def read_block(start, depth)
    if @scan.scan(/```([^\r\n]*)\r?\n/)
      info = @scan[1].strip
      lang = info if info.match?(/\A[a-zA-Z0-9][a-zA-Z0-9_+.#-]{0,63}\z/)
      body = @scan.scan_until(/^```[ \t]*(?=\r?$)/)
      return node(:block_code, start, body.sub(/\r?\n?```[ \t]*\z/, ''), { 'lang' => lang }) if body

      @scan.pos = start
    elsif @scan.scan('\\[')
      formula = literal(start, :math_block, '\\]')
      return formula if formula && @scan.check(/[\r\n]|\z/)

      @scan.pos = start
    elsif @scan.check(/> ?/)
      return read_quote(start, depth)
    elsif @scan.scan(SEARCH)
      return node(:search, start, @scan[1], { 'label' => @scan[2] })
    end
    nil
  end

  def read_quote(start, depth)
    body = +''
    offsets = []
    while @scan.scan(/> ?/)
      origin = @offset + @scan.pos
      line = @scan.scan(/[^\r\n]*/)
      offsets << [body.bytesize, origin]
      body << line
      break unless @scan.scan(/\r?\n(?=>)/)

      body << @scan.matched
    end
    return node(:text, start, @source.byteslice(start...@scan.pos)) if body.empty?

    # Removing each line's quote prefix shifts child ranges by different amounts.
    convert = lambda do |index|
      following = offsets.bsearch_index { |from, _| from > index }
      from, origin = offsets[following ? following - 1 : -1]
      origin + index - from
    end
    restore = lambda do |child|
      child.with(range: convert.call(child.range.begin)...convert.call(child.range.end),
                 children: child.children.map(&restore))
    end
    children = self.class.new(body, budget: @budget).parse(depth + 1)
    node(:quote, start, nil, {}, children.map(&restore))
  end

  def read_inline(start, depth, in_link)
    if @scan.scan('<plain>')
      return literal(start, :plain, '</plain>')
    elsif @scan.scan('\\(')
      return literal(start, :math_inline, '\\)')
    elsif @scan.scan(/`([^`\r\n]+)`/)
      return node(:code, start, @scan[1])
    elsif @scan.scan(FUNCTION)
      name = @scan[1]
      args = @scan[2]
      params = args.to_s.split(',').to_h do |arg|
        key, val = arg.split('=', 2)
        [key, val || true]
      end
      return group(start, :function, ']', depth, in_link, name, params)
    elsif !in_link && remaining?('](') && @scan.scan(/\??\[(?!\[)/)
      silent = @scan.matched.start_with?('?')
      children, closed, url = read_children(:link, depth + 1, link: true)
      return node(:link, start, url, { 'silent' => silent }, children) if closed && children.present?

      @scan.pos = start
    elsif @scan.scan(FORMAT_OPEN)
      open = @scan.matched
      if %w(* _ __).include?(open)
        if (open == '__' || boundary_at?(start)) && @scan.scan(/[a-z0-9 \u3000\t]+/i)
          value = @scan.matched
          first = @scan.pos - value.bytesize
          child = node(:text, first, value)
          return node(FORMAT.fetch(open), start, nil, {}, [child]) if @scan.scan(Regexp.new(Regexp.escape(open)))
        end
      elsif open != '<center>' || line_boundary_at?(start)
        return group(start, FORMAT.fetch(open), CLOSING_TAGS.fetch(open, open), depth, in_link)
      end
    elsif !in_link && @scan.scan(%r{<(https?://[^\s<>]+)>}i)
      return node(:url, start, @scan[1])
    elsif !in_link && @scan.check(%r{https?://}i)
      url = bare_url
      return node(:url, start, url) if url
    elsif !in_link && boundary_at?(start) && @scan.scan(/@([a-z0-9_][a-z0-9_.-]*)(?:@([a-z0-9_][a-z0-9_.-]*))?/i)
      acct = @scan.matched.delete_prefix('@').sub(/[.-]+\z/, '')
      unless acct.match?(/[.-]@/)
        @scan.pos = start + acct.bytesize + 1
        return node(:mention, start, acct)
      end
    elsif !in_link && boundary_at?(start) && @scan.scan(/[#＃]/)
      value = balanced_text(TAG_RUN, PAIRS)
      return node(:hashtag, start, value) unless value.empty? || value.match?(/\A[0-9]+\z/)
    elsif boundary_at?(start) && @scan.scan(/:([a-zA-Z0-9_+-]+):(?![a-zA-Z0-9])/)
      return node(:emoji, start, @scan.matched)
    end

    @scan.pos = start
    nil
  end

  def remaining?(delimiter)
    last = @last_closer.fetch(delimiter) { @last_closer[delimiter] = @source.byterindex(delimiter) || -1 }
    last >= @scan.pos
  end

  def balanced_text(run, pairs)
    start = @scan.pos
    stack = []
    until @scan.eos?
      next if @scan.skip(run)

      pos = @scan.pos
      char = @scan.getch
      if !stack.empty? && stack.last.first == char
        stack.pop
      elsif pairs.key?(char)
        raise Limit if stack.size >= MAX_DEPTH

        stack << [pairs.fetch(char), pos]
      else
        @scan.pos = pos
        break
      end
    end
    @scan.pos = stack.first.last if stack.any?
    @source.byteslice(start...@scan.pos)
  end

  def bare_url
    prefix = @scan.scan(%r{https?://}i)
    return unless prefix

    value = balanced_text(URL_RUN, { '(' => ')', '[' => ']' })
    trimmed = value.sub(/[.,]+\z/, '')
    @scan.pos -= value.bytesize - trimmed.bytesize
    prefix + trimmed unless trimmed.empty?
  end

  def link_destination
    start = @scan.pos
    @scan.pos += 2
    url = if @scan.scan(%r{<(https?://[^\s<>]+)>}i)
            @scan[1]
          else
            bare_url
          end
    return url if url && @scan.scan(')')

    @scan.pos = start
    nil
  end

  def boundary_at?(start)
    start.zero? || !@source.getbyte(start - 1).chr.match?(/[a-zA-Z0-9]/)
  end

  def line_boundary_at?(start)
    start.zero? || [10, 13].include?(@source.getbyte(start - 1))
  end

  def literal(start, type, ending)
    content_start = @scan.pos
    if remaining?(ending) && (stop = @source.byteindex(ending, content_start))
      content = @source.byteslice(content_start...stop)
      if !content.empty? && (type != :math_inline || !content.match?(/[\r\n]/))
        @scan.pos = stop + ending.bytesize
        content = content.sub(/\A\r?\n/, '').sub(/\r?\n\z/, '') if %i(plain math_block).include?(type)
        return node(type, start, content)
      end
    end
    @scan.pos = start
    nil
  end

  def group(start, type, closing, depth, link, value = nil, args = {})
    unless remaining?(closing)
      @scan.pos = start
      return
    end
    children, closed = read_children(Regexp.new(Regexp.escape(closing)), depth + 1, link: link)
    closed = false if type == :center && !@scan.check(/[\r\n]|\z/)
    return node(type, start, value, args, children) if closed

    @scan.pos = start
    nil
  end
end
