# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'MFM posts and incoming activities', :aggregate_failures do
  include_context 'with API authentication', oauth_scopes: 'read:statuses write:statuses'

  let(:mime) { Wxw::MisskeyMfm::MIME }
  let(:original) { '$[x2 **Original**]' }
  let(:edited) { '$[fg.color=ff0000 **Edited**]' }

  def note(status)
    serialized_record_json(status, ActivityPub::NoteSerializer, adapter: ActivityPub::Adapter)
  end

  def publish(source)
    post '/api/v1/statuses', headers: headers, params: { status: source, content_type: mime, language: 'en' }
    expect(response).to have_http_status(200)
    user.account.statuses.find(response.parsed_body[:id])
  end

  def change(status, params)
    put "/api/v1/statuses/#{status.id}", headers: headers, params: params
    expect(response).to have_http_status(200)
    status.reload
  end

  def source_for(status)
    get "/api/v1/statuses/#{status.id}/source", headers: headers
    expect(response).to have_http_status(200)
    response.parsed_body
  end

  def history_for(status)
    get "/api/v1/statuses/#{status.id}/history", headers: headers
    expect(response).to have_http_status(200)
    response.parsed_body.pluck(:content)
  end

  def expect_resolved_mention(status, recipient, expected_source, serializer)
    content = Nokogiri::HTML5.fragment(response.parsed_body[:content])
    expect(content.css('a.u-url.mention').pluck('href')).to eq [recipient.url]
    expect(status.text).to eq expected_source
    expect(status.active_mentions.pluck(:account_id)).to eq [recipient.id]
    expect(source_for(status)).to include(text: expected_source, content_type: mime)
    object = serialized_record_json(status, serializer, adapter: ActivityPub::Adapter).fetch('object')
    expect(object['source']).to eq('content' => expected_source, 'mediaType' => mime)
    expect(object['tag'].select { |tag| tag['type'] == 'Mention' }.pluck('href')).to eq [recipient.uri]
  end

  def expect_emoji_activity(status, serializer, codes)
    source = codes.join
    expect(Nokogiri::HTML5.fragment(response.parsed_body[:content]).text).to eq source
    expect(response.parsed_body[:emojis].pluck(:shortcode)).to match_array(codes.uniq.map { |code| code.delete(':') })
    object = serialized_record_json(Status.find(status.id), serializer, adapter: ActivityPub::Adapter).fetch('object')
    wire = Nokogiri::HTML5.fragment(object.fetch('content')).text
    expect(wire).to eq codes.join("\u200B")
    expect(wire.scan(CustomEmoji::SCAN_RE).flatten).to eq(codes.map { |code| code.delete(':') })
    expect(object.dig('contentMap', 'en')).to eq object['content']
    expect(object.fetch('tag').select { |tag| tag['type'] == 'Emoji' }.pluck('name')).to match_array(codes.uniq)
    expect(object['source']).to eq('content' => source, 'mediaType' => mime)
    expect(source_for(status)).to include(text: source)
  end

  it 'publishes enhanced REST content and a portable ActivityPub Create with the original source' do
    status = publish(original)
    expect(response.parsed_body[:content]).to include('font-size: 200%;')
    expect(Nokogiri::HTML5.fragment(response.parsed_body[:content]).at_css('strong').text).to eq 'Original'
    expect(status).to have_attributes(text: original, wxw_content_type: mime)
    object = note(status)
    expect(object['source']).to eq('content' => original, 'mediaType' => mime)
    expect(object).to_not have_key('_misskey_content')
    expect(object['content']).to_not include('wxw-mfm-', 'data-wxw-mfm')
    expect(object.dig('contentMap', 'en')).to eq object['content']
    create = serialized_record_json(status, ActivityPub::CreateNoteSerializer, adapter: ActivityPub::Adapter)
    expect(create.dig('object', 'source')).to eq object['source']
    expect(source_for(status)).to include(text: original, content_type: mime)
  end

  it 'federates blur as italics and preserves the interactive blur on the web' do
    source = 'Before $[blur **answer**] after'
    status = publish(source)
    web = Nokogiri::HTML5.fragment(response.parsed_body[:content])
    expect(web.at_css('.wxw-mfm-blur strong')&.text).to eq 'answer'

    object = note(status)
    expect(object['content']).to eq 'Before <i><strong>answer</strong></i> after'
    expect(object.dig('contentMap', 'en')).to eq object['content']
    expect(object['source']).to eq('content' => source, 'mediaType' => mime)
  end

  it 'returns the latest source on direct Note fetch and on Update' do
    status = publish(original)
    change(status, { status: edited })
    expect(response.parsed_body[:content]).to include('color: #ff0000;')
    expect(status).to have_attributes(text: edited, wxw_content_type: mime)
    update = serialized_record_json(status, ActivityPub::UpdateNoteSerializer, adapter: ActivityPub::Adapter)
    expect(update.dig('object', 'source')).to eq('content' => edited, 'mediaType' => mime)
    get "/@#{user.account.username}/#{status.id}", headers: { 'Accept' => 'application/activity+json' }
    expect(response).to have_http_status(200)
    expect(response.parsed_body['source']).to eq update.dig('object', 'source')
  end

  it 'federates adjacent custom emoji on Create and Update while preserving local HTML and source' do
    %w(cat fox).each { |code| Fabricate(:custom_emoji, shortcode: code) }
    status = publish(':cat::cat:')
    expect_emoji_activity(status, ActivityPub::CreateNoteSerializer, %w(:cat: :cat:))
    change(status, { status: ':cat::fox:' })
    expect_emoji_activity(status, ActivityPub::UpdateNoteSerializer, %w(:cat: :fox:))
    expect(history_for(status).map { |html| Nokogiri::HTML5.fragment(html).text }).to eq %w(:cat::cat: :cat::fox:)
  end

  it 'stores resolved prose mentions in local MFM sources, edit history and outgoing activities' do
    recipient = Fabricate(:account, username: 'canonical', domain: 'remote.example', protocol: :activitypub,
                                    uri: 'https://remote.example/users/canonical', url: 'https://remote.example/@canonical')
    resolver = instance_double(ResolveAccountService)
    allow(ResolveAccountService).to receive(:new).and_return(resolver)
    allow(resolver).to receive(:call).with('alias@old.example').and_return(recipient)
    literal = '@alias@old.example'
    first = "猫 $[x2 #{literal}] `#{literal}`"
    second = "> 🍵 #{literal}\r\n> <plain>#{literal}</plain>"
    expected_history = [first, second].map { |source| source.sub(literal, "@#{recipient.acct}") }
    status = publish(first)
    expect_resolved_mention(status, recipient, expected_history.first, ActivityPub::CreateNoteSerializer)
    status = change(status, { status: second })
    expect_resolved_mention(status, recipient, expected_history.last, ActivityPub::UpdateNoteSerializer)
    history_for(status)
    expect(response.parsed_body.map { |version| version.dig(:source, :text) }).to eq expected_history
  end

  it 'exposes portable layout, colors and sizes in both REST and federated HTML' do
    status = publish("<center>$[x3 $[fg.color=12345678 **Color**]]</center>\n$[bg.color=abcd Back] $[border.color=a0f Edge]\n```js\nlet x\n```")
    [[response.parsed_body[:content], 'span', 'span'], [note(status).fetch('content'), 'b', 'i']].each do |content, zoom, effect|
      html = Nokogiri::HTML5.fragment(content)
      expect(html.at_css(%(div[style="text-align: center;"] #{zoom}[style="font-size: 400%;"] #{effect}[style*="color: #12345678;"] strong)).text).to eq 'Color'
      expect(html.at_css(%(#{effect}[style*="background-color: #abcd;"])).text).to eq 'Back'
      expect(html.at_css(%(#{effect}[style*="border-color: #a0f;"])).text).to eq 'Edge'
      expect(html.at_css('pre code').text).to eq 'let x'
      expect(content).to_not match(/wxw-mfm-(?:center|x[234]|fg|bg|border|code)/)
    end
  end

  it 'restores formatting per revision after a format-only edit' do
    status = publish(original)
    change(status, { status: edited })
    change(status, { content_type: 'text/plain' })
    expect(status).to have_attributes(text: edited, wxw_content_type: 'text/plain')
    expect(note(status)).to_not have_key('source')
    contents = history_for(status)
    expect(response.parsed_body.pluck(:source)).to eq([{ 'text' => original, 'content_type' => mime }, { 'text' => edited, 'content_type' => mime }, nil])
    expect(contents[0]).to include('font-size: 200%;')
    expect(contents[1]).to include('color: #ff0000;')
    expect(Nokogiri::HTML5.fragment(contents[2]).text).to eq edited
    expect(status.edits.ordered.map(&:wxw_content_type)).to eq [mime, mime, 'text/plain']
    expect(source_for(status)).to include(text: edited, content_type: 'text/plain')
  end

  it 'shows public edit history without author source fields' do
    status = publish(original)
    change(status, { status: edited })
    get "/api/v1/statuses/#{status.id}/history"
    expect(response).to have_http_status(200)
    expect(response.parsed_body.pluck(:source)).to all(be_nil)
    expect(response.parsed_body.first[:content]).to include('font-size: 200%;')
  end

  it 'collects and delivers mentions and hashtags only from parsed prose' do
    alice = Fabricate(:account, username: 'alice')
    hidden = Fabricate(:account, username: 'hidden')
    source = "$[x2 @alice #visible] <plain>@hidden #hidden</plain>\n```\n@hidden #hidden\n```"
    status = publish(source)
    expect(status.text).to eq source
    expect(status.active_mentions.pluck(:account_id)).to eq [alice.id]
    expect(status.mentions.where(account: hidden)).to be_empty
    expect(status.tags.pluck(:name)).to eq ['visible']
    document = Nokogiri::HTML5.fragment(response.parsed_body[:content])
    expect(document.css('a.u-url.mention').map(&:text)).to eq ['@alice']
    expect(document.css('a.mention.hashtag').map(&:text)).to eq ['#visible']
    expect(document.at_css('pre code').text).to eq '@hidden #hidden'
    expect(document.text.scan('@hidden #hidden').size).to eq 2
    tags = note(status)['tag']
    expect(tags.select { |tag| tag['type'] == 'Mention' }.pluck('href')).to eq [ActivityPub::TagManager.instance.uri_for(alice)]
    expect(tags.select { |tag| tag['type'] == 'Hashtag' }.pluck('name')).to eq ['#visible']
  end

  it 'retains whitespace and the chosen format through scheduled publication' do
    user.settings['wxw_default_api_post_format'] = 'mfm'
    user.save!
    source = "  $[sparkle :cat:]\n> quoted\n"
    post '/api/v1/statuses', headers: headers, params: { status: source, scheduled_at: 1.hour.from_now.iso8601 }
    expect(response).to have_http_status(200)
    scheduled = ScheduledStatus.find(response.parsed_body[:id])
    expect(scheduled.params).to include('text' => source, 'content_type' => mime)
    user.settings['wxw_default_api_post_format'] = 'plain'
    user.save!
    PublishScheduledStatusWorker.new.perform(scheduled.id)
    expect(source_for(user.account.statuses.first)).to include(text: source, content_type: mime)
  end

  context 'with an incoming Note' do
    let(:sender) { Fabricate(:account, domain: 'remote.example', uri: 'https://remote.example/users/alice') }
    let(:html) { '<p><b>Original</b></p>' }
    let(:updated) { Time.current.utc.change(usec: 0) }
    let(:object) do
      { 'id' => 'https://remote.example/notes/native-mfm', 'type' => 'Note', 'attributedTo' => sender.uri,
        'to' => ['https://www.w3.org/ns/activitystreams#Public'], 'published' => 1.hour.ago.utc.iso8601,
        'content' => html, 'source' => { 'mediaType' => mime, 'content' => original }, '_misskey_content' => 'lower priority' }
    end

    def receive_note(type, changes = {})
      payload = object.merge(changes)
      activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{object.fetch('id')}##{type.downcase}",
                   'type' => type, 'actor' => sender.uri, 'object' => payload }
      "ActivityPub::Activity::#{type}".constantize.new(activity, sender, delivery: true, delivered_to_account_id: user.account.id).perform
      Status.find_by!(uri: payload['id'])
    end

    def receive_source_edit
      receive_note('Update', 'source' => nil, '_misskey_content' => edited, 'updated' => updated.iso8601)
    end

    it 'prioritizes typed source and tracks edits which leave the remote HTML identical' do
      status = receive_note('Create')
      expect(status).to have_attributes(text: original, wxw_content_type: mime)
      expect(status.wxw_status_setting.settings).to eq('text_type' => 'mfm')
      expect(source_for(status)).to include(text: original, content_type: mime)
      expect(note(status)).to_not have_key('source')
      status = receive_source_edit
      expect(status).to have_attributes(text: edited, wxw_content_type: mime, edited_at: updated)
      expect(status.edits.ordered.pluck(:text)).to eq [original, edited]
      get "/api/v1/statuses/#{status.id}", headers: headers
      expect(response.parsed_body[:content]).to include('color: #ff0000;', 'Edited')
      stale = receive_note('Update', 'updated' => (updated - 1.second).iso8601)
      expect(stale.text).to eq edited
    end

    it 'clears a removed source, retains both earlier snapshots, and falls back to HTML' do
      receive_note('Create')
      receive_source_edit
      object.except!('source', '_misskey_content')
      status = receive_note('Update', 'updated' => (updated + 1.second).iso8601)
      expect(status).to have_attributes(text: html, wxw_content_type: 'text/html', wxw_status_setting: nil)
      expect(status.edits.ordered.pluck(:text)).to eq [original, edited, html]
      expect(status.edits.ordered.map(&:wxw_content_type)).to eq [mime, mime, 'text/html']
      get "/api/v1/statuses/#{status.id}", headers: headers
      expect(response.parsed_body[:content]).to eq html
      contents = history_for(status)
      expect(contents[0]).to include('font-size: 200%;')
      expect(contents[1]).to include('color: #ff0000;')
      expect(contents[2]).to eq html
    end

    it 'records a format-only change when the fallback HTML has identical bytes' do
      object.delete('content')
      object['contentMap'] = { 'en' => original }
      receive_note('Create')
      object.except!('source', '_misskey_content')
      status = receive_note('Update', 'updated' => updated.iso8601)
      expect(status.edits.ordered.pluck(:text)).to eq [original, original]
      expect(status.edits.ordered.map(&:wxw_content_type)).to eq [mime, 'text/html']
      expect(history_for(status).first).to include('font-size: 200%;')
      expect(status.wxw_status_setting).to be_nil
    end

    it 'stores legacy MFM verbatim and limits remote settings to its format flag' do
      source = "  <center>猫</center>\n"
      status = receive_note('Create', 'source' => nil, '_misskey_content' => source)
      expect(status).to have_attributes(text: source, wxw_content_type: mime)
      expect(WxwStatusSetting.new(status: status, settings: { 'text_type' => 'html' })).to_not be_valid
      expect(WxwStatusSetting.new(status: status, settings: { 'text_type' => 'mfm', 'remote_visibility' => 'private' })).to_not be_valid
    end

    it 'preserves typed and legacy remote source bytes despite a canonical Mention tag' do
      recipient = user.account
      tags = [{ 'type' => 'Mention', 'name' => "@#{recipient.username}", 'href' => ActivityPub::TagManager.instance.uri_for(recipient) }]
      first = "  $[x2 @alias@old.example]\r\n"
      second = "> 🍵 @alias@old.example  \n"
      status = receive_note('Create', 'source' => { 'mediaType' => mime, 'content' => first }, 'tag' => tags)
      expect(status.text).to eq first
      expect(status.active_mentions.pluck(:account_id)).to eq [recipient.id]
      status = receive_note('Update', 'source' => nil, '_misskey_content' => second, 'tag' => tags, 'updated' => updated.iso8601)
      expect(status.active_mentions.pluck(:account_id)).to eq [recipient.id]
      expect(source_for(status)).to include(text: second, content_type: mime)
      expect(status.edits.ordered.pluck(:text)).to eq [first, second]
    end

    it 'uses the author domain for emoji even when the received HTML has no shortcode' do
      emoji = Fabricate(:custom_emoji, shortcode: 'cat', domain: sender.domain)
      Fabricate(:custom_emoji, shortcode: 'cat')
      status = receive_note('Create', 'source' => { 'mediaType' => mime, 'content' => '$[spin :cat:] <plain>:inert:</plain>' })
      expect(status.emojis).to contain_exactly(emoji)
      expect(status.wxw_mfm_formatter.emoji_text).to eq ':cat:'
    end
  end
end
