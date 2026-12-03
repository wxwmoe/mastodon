# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Wxw::MisskeyMfm do
  def mfm(source, **options)
    Wxw::MisskeyMfm::Formatter.new(source, { enhanced: true }.merge(options))
  end

  it 'renders each effect and all spin directions from the Hub examples' do
    %w(tada jelly spin shake twitch bounce jump rainbow).each do |effect|
      html = mfm("$[#{effect}.speed=5s,delay=-1s 🍮]").to_s
      element = Nokogiri::HTML5.fragment(html).at_css(".wxw-mfm-#{effect}")
      expect(element.text).to eq '🍮'
      expect(element['data-wxw-mfm-speed']).to eq '5s'
      expect(element['data-wxw-mfm-delay']).to eq '-1s'
    end
    expect(mfm('***🍮*** $[sparkle 🍮]').to_s).to include('wxw-mfm-tada', 'wxw-mfm-sparkle')
    %w(x y).product(%w(left alternate)).each do |axis, direction|
      node = Nokogiri::HTML5.fragment(mfm("$[spin.#{axis},#{direction} S]").to_s).at_css('.wxw-mfm-spin')
      expect(node['data-wxw-mfm-axis']).to eq axis
      expect(node['data-wxw-mfm-direction']).to eq(direction == 'left' ? 'reverse' : 'alternate')
    end
  end

  it 'renders block, inline and literal syntax with the original Unicode', :aggregate_failures do
    source = "<center>**猫** <small>🤝🏾</small></center>\n> a\n> b\n```ais\n<: \"hi\"\n```\n$[ruby $[fg.color=f09 猫] ねこ] $[unixtime 1701356400]\nsyntax 検索\n`a` <i>b</i> ~~c~~\n\\(x+y\\)\n<plain>:cat: @alice\n#tag</plain>"
    html = Nokogiri::HTML5.fragment(mfm(source).to_s)
    expect(html.at_css('div[style="text-align: center;"] strong').text).to eq '猫'
    expect(html.at_css('blockquote').inner_html).to include('a<br>b')
    expect(html.at_css('code.language-ais').text).to eq '<: "hi"'
    expect(html.at_css('ruby span[style="color: #f09;"]').text).to eq '猫'
    expect(html.at_css('rt').text).to eq 'ねこ'
    expect(html.at_css('time')['datetime']).to eq Time.at(1_701_356_400).utc.iso8601
    expect(html.at_css('.wxw-mfm-search')['data-wxw-mfm-query']).to eq 'syntax'
    expect(html.css('em, del').map(&:text)).to eq %w(b c)
    expect(html.css('code').map(&:text)).to include('a', 'x+y')
    expect(html.at_css('.wxw-mfm-plain br')).to be_present
    expect(html.at_css('small').text).to eq '🤝🏾'
  end

  it 'keeps silent URLs visible to moderation and literal entities out of metadata' do
    formatter = mfm('?[**silent**](https://one.test/) https://two.test/a_(b). #cat :cat: <plain>#no :no:</plain> `#other :other:`')
    expect(formatter.urls.map(&:host)).to eq %w(one.test two.test)
    expect(formatter.preview_urls.map(&:host)).to eq ['two.test']
    expect(formatter.antispam_text).to include('https://one.test/')
    expect(formatter.entity_text).to eq '#cat'
    expect(formatter.emoji_text).to eq ':cat:'
    expect(formatter.to_s).to include('<strong', 'https://two.test/a_(b)')
  end

  it 'delimits recognized emoji in federated HTML and preserves literal text and link destinations' do
    source = '猫:cat::fox:🍮 $[spin :cat:] <plain>x:cat:y</plain> `x:cat:y` https://example.org/:cat: x:missing:y'
    emojis = %w(cat fox).map { |code| Fabricate.build(:custom_emoji, shortcode: code) }
    formatter = mfm(source, enhanced: false, federation: true, federated_emojis: emojis)
    html = Nokogiri::HTML5.fragment(formatter.to_s)
    expect(html.text).to eq "猫\u200B:cat:\u200B:fox:\u200B🍮 :cat: x:cat:y x:cat:y https://example.org/:cat: x:missing:y"
    expect(html.at_css('a')['href']).to eq 'https://example.org/:cat:'
    expect(formatter.plain_text).to_not include("\u200B")
    expect(mfm(source, enhanced: false).to_s).to_not include("\u200B")
  end

  it 'spaces emoji across inline markup, preserving line breaks, block boundaries and existing separators', :aggregate_failures do
    emojis = [Fabricate.build(:custom_emoji, shortcode: 'cat')]
    options = { enhanced: false, federation: true, federated_emojis: emojis }
    zws = "\u200B"
    {
      ':cat:' => ':cat:',
      '猫:cat:' => "猫#{zws}:cat:",
      ':cat::cat:' => ":cat:#{zws}:cat:",
      '猫:cat::cat:' => "猫#{zws}:cat:#{zws}:cat:",
      '猫**:cat:**[:cat:](https://example.org)猫' => "猫#{zws}:cat:#{zws}:cat:#{zws}猫",
      "猫　:cat:\t猫" => "猫　:cat:\t猫",
      ":cat:#{zws}**:cat:**" => ":cat:#{zws}:cat:",
    }.each do |source, wire|
      html = Nokogiri::HTML5.fragment(mfm(source, **options).to_s)
      expect(html.text).to eq(wire)
      expect(html.text.scan(CustomEmoji::SCAN_RE).flatten).to eq(source.scan(':cat:').map { 'cat' })
    end

    html = mfm("**:cat:**\n:cat:\n> :cat:\n:cat:", **options).to_s
    expect(html).to include('<strong>:cat:</strong><br>:cat:', '<blockquote>:cat:</blockquote>:cat:')
    expect(html).to_not include(zws, "\0")
  end

  it 'preserves query parameters and fragments in bare and labelled links' do
    url = 'https://example.org/$search?a=1&b=2#cat'
    formatter = mfm("?[silent](#{url}) [open](#{url}) #{url},")
    expect(Nokogiri::HTML5.fragment(formatter.to_s).css('a').pluck('href')).to eq [url] * 3
    expect(formatter.preview_urls.map(&:to_s)).to eq [url] * 2
    expect(formatter.entity_text).to be_empty
  end

  it 'preserves formatted ruby bases, multiword readings and block boundaries' do
    source = "<center>\n$[ruby **東京** とう きょう]\n</center>\n\\[\nx+y\n\\]"
    html = Nokogiri::HTML5.fragment(mfm(source).to_s)
    expect(html.at_css('div[style] ruby').inner_html).to eq '<strong>東京</strong><rt>とう きょう</rt>'
    expect(html.at_css('div[style] br, pre')).to be_nil
    expect(html.at_css('code').text).to eq 'x+y'
  end

  it 'preserves block math and ruby fallback punctuation in federated HTML', :aggregate_failures do
    source = "\\(inline\\)\n\\[\nx < y\n  z & w\n\\]\n$[ruby **東京** とう きょう]"
    formatter = mfm(source, enhanced: false, federation: true)
    html = Nokogiri::HTML5.fragment(formatter.to_s)

    expect(html.css('code').map(&:text)).to eq ['inline', "x < y\n  z & w"]
    expect(html.css('pre > code').map(&:text)).to eq ["x < y\n  z & w"]
    expect(html.at_css('ruby').inner_html).to eq '<strong>東京</strong><rp>(</rp><rt>とう きょう</rt><rp>)</rp>'
    expect(formatter.plain_text).to eq mfm(source).plain_text
  end

  it 'federates effects without portable styles as italics and preserves their children' do
    effects = %w(jelly tada jump bounce spin shake twitch rainbow sparkle blur flip rotate scale position clickable)
    source = effects.map { |name| "$[#{name} **#{name}**]" }.join(' ')
    html = Nokogiri::HTML5.fragment(mfm("#{source} ***shorthand***", enhanced: false, federation: true).to_s)

    expect(html.css('i > strong').map(&:text)).to eq effects
    expect(html.css('i').map(&:text)).to eq effects + ['shorthand']
  end

  it 'resets only the italics introduced by a styled federated fallback' do
    source = '<i>$[fg.color=f09 first]</i> $[blur $[border second]] $[font.serif third] $[bg.color=abc <i>fourth</i>]'
    html = Nokogiri::HTML5.fragment(mfm(source, enhanced: false, federation: true).to_s)

    expect(html.at_css('em > i')['style']).to eq 'color: #f09;'
    expect(html.at_css('i:not([style]) > i')['style']).to include('border-style: solid;')
    expect(html.at_css('i:not([style]) > i')['style']).not_to include('font-style: normal;')
    expect(html.at_css('i[style^="font-family"]')['style']).to eq 'font-family: serif; font-style: normal;'
    expect(html.at_css('i[style="background-color: #abc; font-style: normal;"] > em').text).to eq 'fourth'
  end

  it 'resolves competing spin directions and leaves unspecified borders to the theme' do
    html = Nokogiri::HTML5.fragment(mfm('$[spin.left,alternate,speed=0s x] $[border y]').to_s)
    spin = html.at_css('.wxw-mfm-spin')
    expect(spin['data-wxw-mfm-direction']).to eq 'reverse'
    expect(spin['data-wxw-mfm-speed']).to eq '0s'
    expect(html.at_css('span[style*="border-style:"]')['style']).to_not include('border-color')
  end

  it 'keeps malformed functions and unknown syntax readable and bounds recursive input' do
    expect(mfm('$[new.abc X]').plain_text).to eq '$[new.abc X]'
    expect(mfm('before $[spin unclosed').plain_text).to eq 'before $[spin unclosed'
    expect { mfm("#{'$[spin ' * 64}x#{']' * 64}") }.to raise_error(Wxw::MisskeyMfm::Parser::Limit)
    expect(mfm('猫' * 20_000).plain_text.size).to eq 20_000
    nodes = Wxw::MisskeyMfm::Parser.new('猫 $[spin 🍮]').parse
    expect('猫 $[spin 🍮]'.byteslice(nodes.last.range)).to eq '$[spin 🍮]'
  end

  it 'limits portable HTML to local rules and keeps visual classes out of ordinary remote HTML' do
    source = '<img src=x> $[border.style=ridge,width=4,radius=2,color=abc,noclip $[position.x=1.5 z]]'
    html = mfm(source, enhanced: false).to_s
    expect(html).to include('&lt;img', 'border-width: 4px;', 'border-color: #abc;')
    expect(html).to_not include('wxw-mfm-', 'data-wxw-mfm', 'border-style: ridge')
    expect(HtmlAwareFormatter.new('<span class="wxw-mfm-spin" data-wxw-mfm-speed="1s">a</span>', false).to_s).to_not include('wxw-mfm-spin', 'data-wxw')
  end

  it 'balances URL delimiters, keeps multiline quotes intact and excludes literal-only entities' do
    source = "> **first\n> second**\n?[one](https://one.test/a(b))[two](<https://two.test/猫>)\n$[unknown @hidden :no:] #123"
    formatter = mfm(source)
    html = Nokogiri::HTML5.fragment(formatter.to_s)
    expect(html.at_css('blockquote strong').inner_html).to eq 'first<br>second'
    expect(html.css('a').map(&:text)).to eq %w(one two)
    expect(formatter.emoji_text).to be_empty
    expect(formatter.entity_text).to be_empty
    expect { |b| formatter.rewrite_mentions(&b) }.to_not yield_control
  end

  it 'uses the existing MFM tree for repeated mentions and excludes literal contexts' do
    source = "> 猫 $[x2 @alice]\r\n> > 🍵 @alice.\n<plain>@alice</plain> `@alice` [@alice](https://example.org/) $[unknown @alice]"
    nodes = Wxw::MisskeyMfm::Parser.new(source).parse
    allow(Wxw::MisskeyMfm::Parser).to receive(:new).and_call_original
    formatter = mfm(source, nodes: nodes)
    calls = []

    result = formatter.rewrite_mentions do |_match, acct|
      calls << acct
      "@renamed_#{calls.size}@example.org"
    end

    expect(result).to eq source.sub('$[x2 @alice]', '$[x2 @renamed_1@example.org]').sub('🍵 @alice.', '🍵 @renamed_2@example.org.')
    expect(formatter.rewrite_mentions { |match, _acct| match }).to equal(source)
    expect(calls).to eq %w(alice alice)
    expect(Wxw::MisskeyMfm::Parser).to_not have_received(:new)
  end

  it 'keeps the official border, font, transform and size variants' do
    Wxw::MisskeyMfm::Formatter::BORDERS.each do |style|
      html = mfm("$[border.style=#{style},width=4,radius=3,color=f0a,noclip $[position.x=1.5,y=-1 text]]").to_s
      expect(html).to include('data-wxw-mfm-clip="off"', 'data-wxw-mfm-x="1.5"')
      if Sanitize::RichTextStyles::KEYWORDS.fetch('border-style').include?(style)
        expect(html).to include("border-style: #{style};")
      else
        expect(html).to include(%(data-wxw-mfm-border="#{style}"))
      end
    end
    Wxw::MisskeyMfm::Formatter::FONTS.each do |font|
      html = mfm("$[font.#{font} T]").to_s
      expect(html).to include(%w(math emoji).include?(font) ? %(data-wxw-mfm-font="#{font}") : "font-family: #{font};")
    end
    html = mfm('$[flip.h,v A] $[rotate.deg=30 B] $[scale.x=4,y=2 C] $[bg.color=ff0a D]').to_s
    expect(html).to include('data-wxw-mfm-axis="both"', 'data-wxw-mfm-deg="30"', 'data-wxw-mfm-y="2"', 'background-color: #ff0a')
    [true, false].each do |enhanced|
      html = mfm('$[x4 $[x3 $[x2 $[fg.color=11223344 X]]]]', enhanced: enhanced).to_s
      expect(html).to include('600%', '250%', '100%', 'color: #11223344;')
      expect(html).to_not match(/wxw-mfm-(?:x[234]|fg)/)
    end
  end

  it 'checks both incoming candidates independently and accepts unformatted MFM' do
    [nil, {}, '', '  ', 123, "#{'$[spin ' * 40}x#{']' * 40}"].each do |bad|
      expect(described_class.incoming('source' => { 'mediaType' => described_class::MIME, 'content' => bad }, '_misskey_content' => 'legacy')).to eq 'legacy'
    end
    expect(described_class.incoming('source' => { 'mediaType' => described_class::MIME, 'content' => 'plain' }, '_misskey_content' => 'legacy')).to eq 'plain'
    expect(described_class.incoming('source' => { 'mediaType' => 'text/markdown', 'content' => 'md' })).to be_nil
  end
end
