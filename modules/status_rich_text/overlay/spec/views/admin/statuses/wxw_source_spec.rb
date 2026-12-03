# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'admin/statuses/_wxw_source.html.haml' do
  it 'shows saved HTML as escaped source without running it through the formatter' do
    source = "<p onclick=\"alert(1)\">Original &amp; text</p>\n</code></pre><script>alert(1)</script>"
    status = Fabricate.build(:status, text: source, wxw_content_type: 'text/html')

    render partial: 'admin/statuses/wxw_source', locals: { status: status }

    document = Nokogiri::HTML5.fragment(rendered)
    expect(document.at_css('.wxw-status-source > h3').text).to eq 'Source code'
    expect(document.at_css('.status__content + small').text).to eq 'text/html'
    expect(document.at_css('pre code').text).to eq source
    expect(document.css('script, [onclick]')).to be_empty
  end

  it 'preserves Markdown syntax and whitespace' do
    source = "# Heading\n\n```ruby\n  puts '<tag>'\n```"
    status = Fabricate.build(:status, text: source, wxw_content_type: 'text/markdown')

    render partial: 'admin/statuses/wxw_source', locals: { status: status }

    document = Nokogiri::HTML5.fragment(rendered)
    expect(document.at_css('pre code').text).to eq source
    expect(document.at_css('.status__content + small').text).to eq 'text/markdown'
  end

  it 'omits the source section for plain text' do
    render partial: 'admin/statuses/wxw_source', locals: { status: Fabricate.build(:status, text: 'Plain text') }

    expect(rendered.strip).to be_empty
  end

  it 'shows the stored HTML and its media type for a remote status without an author source' do
    source = '<p>Received <em>body</em> &amp; notes</p>'
    status = Fabricate.build(:status, account: Fabricate.build(:account, domain: 'remote.example'), text: source)

    render partial: 'admin/statuses/wxw_source', locals: { status: status }

    document = Nokogiri::HTML5.fragment(rendered)
    expect(document.at_css('.wxw-status-source > small').text).to eq 'text/html'
    expect(document.at_css('pre code').text).to eq source
  end

  if defined?(Wxw::MisskeyMfm)
    it 'keeps a remote MFM source distinct from received HTML' do
      source = '$[spin :cat::cat:]'
      status = Fabricate.build(:status, account: Fabricate.build(:account, domain: 'remote.example'), text: source, wxw_content_type: Wxw::MisskeyMfm::MIME)

      render partial: 'admin/statuses/wxw_source', locals: { status: status }

      document = Nokogiri::HTML5.fragment(rendered)
      expect(document.at_css('.wxw-status-source > small').text).to eq 'text/x.misskeymarkdown'
      expect(document.at_css('pre code').text).to eq source
    end
  end
end
