# frozen_string_literal: true

class Wxw::MarkdownMentionRanges
  def initialize(text, tree, prepared, placeholders)
    @text = text
    @tree = tree
    @restore = placeholders.invert
    @marker = Regexp.union(@restore.keys)

    # Commonmarker's columns count bytes in the Markdown passed to the parser.
    @lines = [0]
    prepared.b.scan(/\r\n|\r|\n/) { @lines << Regexp.last_match.end(0) }
    @length = prepared.bytesize
    delta = 0
    @substitutions = prepared.to_enum(:scan, @marker).map do
      match = Regexp.last_match
      delta += match[0].bytesize - @restore.fetch(match[0]).bytesize
      [match.bytebegin(0), match.byteend(0), delta]
    end
  end

  def rewrite(mentions)
    ranges = mention_ranges
    return unless ranges && ranges.size == mentions.size

    source = +''
    cursor = 0
    ranges.each_with_index do |range, index|
      mention = mentions[index]
      return nil if range.begin < cursor || @text.byteslice(range) != mention.original

      source << @text.byteslice(cursor...range.begin) << mention.replacement
      cursor = range.end
    end
    source << @text.byteslice(cursor..)
  end

  private

  def mention_ranges
    ranges = []
    stack = [@tree]
    until stack.empty?
      node = stack.pop
      case node.type
      when :link, :code, :code_block then next
      when :html_inline, :html_block then return
      when :text
        value = node.string_content.gsub(@marker, @restore)
        next unless value.include?('@')

        position = node.source_position
        first = byte_offset(position[:start_line], position[:start_column] - 1)
        last = byte_offset(position[:end_line], position[:end_column])
        return unless first && last && last >= first && @text.byteslice(first...last) == value

        value.scan(Account::MENTION_RE) do
          match = Regexp.last_match
          ranges << ((first + match.bytebegin(0))...(first + match.byteend(0)))
        end
      else
        stack.concat(node.each.to_a.reverse)
      end
    end
    ranges
  end

  def byte_offset(line, column)
    return unless line.positive? && column >= 0 && (start = @lines[line - 1])

    offset = start + column
    return if offset > (@lines[line] || @length)

    index = @substitutions.bsearch_index { |_first, last, _delta| last > offset } || @substitutions.size
    return if index < @substitutions.size && offset > @substitutions[index][0]

    offset - (index.zero? ? 0 : @substitutions[index - 1].last)
  end
end
